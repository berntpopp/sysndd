// src/components/analyses/usePubtatorGenesTable.ts
//
// Table orchestration for the PubTator gene-prioritization table
// (PubtatorNDDGenes.vue): prioritization filters, the enrichment-freshness
// notice, Excel export, and the server fspec -> local fields merge. Loading,
// cursor pagination and filters come from useCursorTable. Pure per-column display
// formatting stays in pubtatorEnrichmentDisplay.ts, filter-object helpers
// stay in pubtatorGeneFilters.ts, and the per-gene publication-detail cache
// stays in usePubtatorGenePublications.ts -- this composable orchestrates
// them, it does not fold their logic in.

import { computed, onUnmounted, ref, watch } from 'vue';
import { listPubtatorGenes, type PubtatorGenesResponse } from '@/api/publication';
import { useColumnTooltip } from '@/composables/useColumnTooltip';
import { useCursorTable } from '@/composables/useCursorTable';
import useToast from '@/composables/useToast';
import { useExcelExport } from '@/composables/useExcelExport';
import { usePubtatorGenePublications } from '@/composables/usePubtatorGenePublications';
import { formatLongDate, parseApiDate } from '@/utils/dateUtils';
import { warnAboutCutExport } from '@/utils/exportLimit';
import {
  applyPubtatorGenePrioritizationFilters,
  createDefaultPubtatorGeneFilter,
  CUSTOM_CHOICE,
  readPubtatorGenePrioritization,
  type PubtatorGeneFilter,
} from './pubtatorGeneFilters';
import {
  createPubtatorGeneFields,
  type PubtatorGeneFieldDefinition as FieldDefinition,
} from './pubtatorEnrichmentDisplay';

/** One row of the gene-prioritization listing (mirrors GET /pubtator/genes). */
export interface PubtatorGeneItem {
  gene_symbol: string;
  gene_name: string;
  gene_normalized_id?: string;
  hgnc_id?: string;
  publication_count: number;
  oldest_pub_date?: string;
  is_novel: number;
  pmids?: string;
  // Normalized enrichment metrics (issue #175); null until first refresh.
  observed?: number | null;
  background_count?: number | null;
  enrichment_ratio?: number | null;
  npmi?: number | null;
  fisher_p?: number | null;
  fdr_bh?: number | null;
}

export interface PubtatorGenesTableProps {
  sortInput: string;
  filterInput: string | null;
  pageAfterInput: string;
  pageSizeInput: number;
  fspecInput: string;
}

export type PubtatorGenesTableEmit = (event: 'novel-count', count: number) => void;

interface PubtatorGenesResponseMeta {
  totalItems?: number;
  totalPages?: number;
  prevItemID?: number | null;
  currentItemID?: number;
  nextItemID?: number | null;
  lastItemID?: number | null;
  currentPage?: number;
  fspec?: FieldDefinition[];
  // Enrichment-freshness fields from /pubtator/genes meta (camelCase, like
  // executionTime/totalItems); absent on older API responses.
  enrichmentStatus?: string;
  enrichmentRefreshedAt?: string;
}

/**
 * Unwrap a Plumber response `meta`, always sent scalar-array-wrapped
 * (`[{...}]`) rather than as a bare object, into the plain object pagination
 * code can read. Returns null when the array is missing or empty, so callers
 * skip the pagination update entirely rather than mutating from a partial
 * shape.
 */
export function normalizePubtatorGenesMeta(meta: unknown): PubtatorGenesResponseMeta | null {
  if (Array.isArray(meta) && meta.length > 0) {
    return meta[0] as PubtatorGenesResponseMeta;
  }
  return null;
}

/**
 * Merge server fspec changes into the local fields: the columns follow the
 * curated list (its order and labels; the server only sends key-derived labels
 * such as "Fdr bh"), keep each column's locally-owned `filterable`/`class`, and
 * end with exactly one `actions` column (the expand-row control BTable renders;
 * the server never sends this frontend-only column, and a stray inbound one is
 * dropped). Keys the row only needs as data (the gene link target, the NPMI in
 * the enrichment tooltip) are not shown as columns of their own.
 */
const DATA_ONLY_GENE_KEYS = new Set(['gene_normalized_id', 'hgnc_id', 'npmi']);

export function mergePubtatorGeneFields(
  inboundFields: FieldDefinition[],
  currentFields: FieldDefinition[]
): FieldDefinition[] {
  const curated = createPubtatorGeneFields();
  const rank = (key: string) => {
    const i = curated.findIndex((c) => c.key === key);
    return i < 0 ? curated.length : i;
  };
  const merged = inboundFields
    .filter((f) => f.key !== 'actions' && !DATA_ONLY_GENE_KEYS.has(f.key))
    .sort((a, b) => rank(a.key) - rank(b.key))
    .map((f) => {
      const existing = currentFields.find((x) => x.key === f.key);
      return {
        ...f,
        label: curated.find((c) => c.key === f.key)?.label ?? existing?.label ?? f.label,
        filterable: existing?.filterable ?? false,
        class: existing?.class ?? 'text-start',
      };
    });

  merged.push({
    key: 'actions',
    label: '',
    sortable: false,
    class: 'text-center',
    filterable: false,
  });

  return merged;
}

/**
 * Build a non-blocking notice string from the optional enrichment-freshness
 * meta. Returns null when the ranking is current or the fields are absent
 * (defensive: never throw on a shape the API may not yet send).
 */
export function deriveEnrichmentNotice(
  status: string | undefined,
  refreshedAt: string | undefined
): string | null {
  if (!status || status === 'current') return null;
  if (status === 'missing') {
    return 'Gene ranking not yet computed. Showing raw co-occurrence ordering until the first refresh.';
  }
  if (status === 'stale') {
    const when = refreshedAt ? ` (last refreshed ${formatRefreshedAt(refreshedAt)})` : '';
    return `Gene ranking may be out of date${when}.`;
  }
  return null;
}

/** Long-form UTC date for the freshness notice; the raw value if it does not parse. */
function formatRefreshedAt(value: string): string {
  return parseApiDate(value) ? formatLongDate(value) : value;
}

export function usePubtatorGenesTable(
  props: PubtatorGenesTableProps,
  emit: PubtatorGenesTableEmit
) {
  const { makeToast } = useToast();
  const { getCompactTooltipText } = useColumnTooltip();
  const { isExporting: isWritingExcel, exportToExcel } = useExcelExport();
  const isFetchingExport = ref(false);
  const isExporting = computed(() => isFetchingExport.value || isWritingExcel.value);

  // Table fields (includes the enrichment columns), and the non-blocking notice
  // shown when the gene ranking is not yet computed or is stale.
  const fields = ref<FieldDefinition[]>(createPubtatorGeneFields());
  const enrichmentNotice = ref<string | null>(null);

  // Per-gene publication-detail cache. Scoped to the current filter/sort: every
  // reload resets it, so an expanded row never shows publications fetched under a
  // previous query.
  const {
    fetchPublications,
    getPublications,
    isLoading: isLoadingPublications,
    isCached,
    resetCache: resetPublicationCache,
    cancelAll: cancelAllPublicationFetches,
  } = usePubtatorGenePublications({ makeToast });

  const table = useCursorTable<PubtatorGeneFilter, PubtatorGenesResponse>({
    inputs: props,
    createFilter: createDefaultPubtatorGeneFilter,
    defaultSort: { key: 'enrichment_ratio', order: 'desc' },
    makeToast,
    debounceMs: 0,
    onBeforeLoad: resetPublicationCache,
    fetchPage: ({ sort: sortString, filter: filterString, pageAfter, pageSize }) =>
      listPubtatorGenes({
        sort: sortString,
        filter: filterString,
        page_after: pageAfter,
        page_size: String(pageSize),
        fields: props.fspecInput,
      }),
    onMeta: (meta) => {
      if (Array.isArray(meta.fspec)) {
        fields.value = mergePubtatorGeneFields(meta.fspec as FieldDefinition[], fields.value);
      }
      // Absent on older API responses.
      enrichmentNotice.value = deriveEnrichmentNotice(
        meta.enrichmentStatus as string | undefined,
        meta.enrichmentRefreshedAt as string | undefined
      );
    },
  });
  const { items, sort, sortBy, filter, filter_string, filtered } = table;

  // Prioritization filter options.
  const linkedFilter = readPubtatorGenePrioritization(filter.value);
  const minPublications = ref<string>(linkedFilter.minPublications);
  // A link can carry a value that the selects do not offer, such as an older cut-off.
  const linkedOption = (selected: string, text: string) =>
    selected === CUSTOM_CHOICE ? [{ value: CUSTOM_CHOICE, text }] : [];
  const pubCountOptions = computed(() => [
    { value: 'all', text: 'All' },
    { value: '2', text: '2+' },
    { value: '5', text: '5+' },
    { value: '10', text: '10+' },
    ...linkedOption(minPublications.value, `${filter.value.publication_count.content}+`),
  ]);

  const dateRange = ref<string>(linkedFilter.dateRangeYears);
  const dateRangeOptions = computed(() => [
    { value: 'all', text: 'All time' },
    { value: '1', text: 'Last 1 year' },
    { value: '2', text: 'Last 2 years' },
    { value: '5', text: 'Last 5 years' },
    ...linkedOption(dateRange.value, `Since ${filter.value.oldest_pub_date.content}`),
  ]);

  // The filter is replaced as a whole when it comes from a link or is cleared.
  watch(filter, (current) => {
    const linked = readPubtatorGenePrioritization(current);
    minPublications.value = linked.minPublications;
    dateRange.value = linked.dateRangeYears;
  });

  // sortBy as a properly typed array for BTable; "any" filter string binding.
  const sortByArray = computed(() => sortBy.value);
  const anyFilterContent = computed({
    get: () => {
      const content = filter.value.any.content;
      return typeof content === 'string' ? content : '';
    },
    set: (value: string) => {
      filter.value.any.content = value || null;
    },
  });

  // Helpers for filter content binding.
  const getFilterContent = (key: string): string => {
    const content = filter.value[key]?.content;
    return typeof content === 'string' ? content : '';
  };

  const setFilterContent = (key: string, value: string) => {
    if (filter.value[key]) {
      filter.value[key].content = value || null;
      filtered();
    }
  };

  // Novel gene count, emitted to the parent whenever it changes.
  const novelCount = computed(
    () => (items.value as PubtatorGeneItem[]).filter((g) => g.is_novel === 1).length
  );
  watch(
    novelCount,
    (count) => {
      emit('novel-count', count);
    },
    { immediate: true }
  );

  const parsePmids = (pmids: string | undefined): string[] => {
    if (!pmids) return [];
    return pmids.split(',').filter((p) => p.trim() !== '');
  };

  const truncateText = (str: string | undefined, n: number): string => {
    if (!str) return '';
    return str.length > n ? `${str.slice(0, n)}...` : str;
  };

  // Fetch publication data lazily via the cache composable on row expansion.
  const handleRowExpand = (item: PubtatorGeneItem) => {
    const pmids = parsePmids(item.pmids);
    if (pmids.length > 0 && !isCached(item.gene_symbol)) {
      fetchPublications(item.gene_symbol, pmids);
    }
  };

  const applyPrioritizationFilters = () => {
    filter.value = applyPubtatorGenePrioritizationFilters(filter.value, {
      minPublications: minPublications.value,
      dateRangeYears: dateRange.value,
    });
    filtered();
  };

  const removeFilters = () => {
    minPublications.value = 'all';
    dateRange.value = 'all';
    table.removeFilters();
  };

  const handleExcelExport = async () => {
    if ((items.value as PubtatorGeneItem[]).length === 0) {
      makeToast('No data to export', 'Warning', 'warning');
      return;
    }

    isFetchingExport.value = true;
    const matchingRows = table.totalRows.value;
    try {
      // All genes that match the filter, not only the page on screen.
      const { data: genes = [] } = await listPubtatorGenes({
        sort: sort.value,
        filter: filter_string.value,
        page_after: 0,
        page_size: 'all',
        fields: `${props.fspecInput},fisher_p`,
      });
      const exportData = (genes as PubtatorGeneItem[]).map((gene) => ({
        gene_symbol: gene.gene_symbol,
        gene_name: gene.gene_name,
        publication_count: gene.publication_count,
        background_count: gene.background_count ?? '',
        enrichment_ratio: gene.enrichment_ratio ?? '',
        npmi: gene.npmi ?? '',
        fisher_p: gene.fisher_p ?? '',
        fdr_bh: gene.fdr_bh ?? '',
        oldest_pub_date: gene.oldest_pub_date || '',
        source: gene.is_novel === 1 ? 'Literature Only' : 'Curated',
        pmids: gene.pmids || '',
      }));

      await exportToExcel(exportData, {
        filename: `pubtator_genes_${new Date().toISOString().split('T')[0]}`,
        sheetName: 'Gene Prioritization',
        headers: {
          gene_symbol: 'Gene Symbol',
          gene_name: 'Gene Name',
          publication_count: 'NDD Publication Count',
          background_count: 'Background (Total) Publications',
          enrichment_ratio: 'Enrichment Ratio',
          npmi: 'NPMI',
          fisher_p: 'Fisher p-value',
          fdr_bh: 'FDR (BH q-value)',
          oldest_pub_date: 'Oldest Publication',
          source: 'Source',
          pmids: 'PMIDs',
        },
      });
      if (!warnAboutCutExport(matchingRows, makeToast)) {
        makeToast('Excel file downloaded', 'Success', 'success');
      }
    } catch (error) {
      makeToast(error, 'Export failed', 'danger');
    } finally {
      isFetchingExport.value = false;
    }
  };

  // Abort all in-flight publication requests on unmount.
  onUnmounted(() => {
    cancelAllPublicationFetches();
  });

  return {
    ...table,
    fields,
    sortByArray,
    enrichmentNotice,
    // prioritization filters
    minPublications,
    pubCountOptions,
    dateRange,
    dateRangeOptions,
    anyFilterContent,
    getFilterContent,
    setFilterContent,
    applyPrioritizationFilters,
    removeFilters,
    // export
    isExporting,
    handleExcelExport,
    // publications (per-gene detail cache passthrough)
    handleRowExpand,
    isLoadingPublications,
    getPublications,
    cancelAllPublicationFetches,
    // helpers
    parsePmids,
    truncateText,
    getCompactTooltipText,
  };
}

export default usePubtatorGenesTable;
