// src/components/analyses/usePubtatorPublicationTable.ts
//
// Columns, annotation helpers and export of the PubTator publication table
// (PubtatorNDDTable.vue). Loading, cursor pagination and filters come from
// useCursorTable.
//
// Parser logic is NOT duplicated here: `parseAnnotations` / `getSegmentClass`
// are the shared helpers from usePubtatorParser.ts (module-level bounded LRU
// cache), and `createLruCache` is reused for the gene-symbols split cache.

import { computed, markRaw, ref } from 'vue';
import {
  useToast,
  useColorAndSymbols,
  useText,
  parsePubtatorTextMemoized,
  getSegmentClass,
} from '@/composables';
import { useCursorTable } from '@/composables/useCursorTable';
import { normalizeSelectOptions } from '@/utils/selectOptions';
import { formatShowingRange } from '@/utils/displayFormat';
import {
  listPubtatorTable,
  listPubtatorTableXlsx,
  type PubtatorTableResponse,
} from '@/api/publication';
import { createLruCache } from '@/utils/lruCache';
import Utils from '@/assets/js/utils';

/** Field definition with optional selection properties. */
export interface PubtatorTableField {
  key: string;
  label: string;
  sortable: boolean;
  sortDirection?: string;
  class: string;
  filterable?: boolean;
  selectable?: boolean;
  multi_selectable?: boolean;
}

/** Single column-filter entry (global "any" + per-column). */
export interface PubtatorFilterEntry {
  // Every field on this table uses the 'contains' operator (never 'any'/'all'
  // — see createEmptyPubtatorFilter below), so content is string-or-null in
  // practice. This also keeps it compatible with TableSearchInput's model
  // (string | null); the broader (string | string[] | null) shape from
  // useUrlParsing's generic FilterField is only used locally where this
  // component calls filterStrToObj.
  content: string | null;
  join_char: string | null;
  operator: string;
}

export type PubtatorFilter = Record<string, PubtatorFilterEntry>;

/**
 * Single source of truth for the empty PubTator-table filter shape, used by
 * both the initial `filter` ref and `removeFilters()` so the two can't drift.
 */
export function createEmptyPubtatorFilter(): PubtatorFilter {
  return {
    any: { content: null, join_char: null, operator: 'contains' },
    search_id: { content: null, join_char: null, operator: 'contains' },
    pmid: { content: null, join_char: null, operator: 'contains' },
    doi: { content: null, join_char: null, operator: 'contains' },
    title: { content: null, join_char: null, operator: 'contains' },
    journal: { content: null, join_char: null, operator: 'contains' },
    date: { content: null, join_char: null, operator: 'contains' },
    score: { content: null, join_char: null, operator: 'contains' },
    gene_symbols: { content: null, join_char: null, operator: 'contains' },
    text_hl: { content: null, join_char: null, operator: 'contains' },
    // Virtual field for row expansion.
    details: { content: null, join_char: null, operator: 'contains' },
  };
}

/** Default table columns (overridden by the server-supplied fspec on load). */
export function defaultPubtatorTableFields(): PubtatorTableField[] {
  return [
    {
      key: 'search_id',
      label: 'Search ID',
      sortable: true,
      sortDirection: 'asc',
      class: 'text-start',
      filterable: true,
    },
    { key: 'pmid', label: 'PMID', sortable: true, class: 'text-start', filterable: true },
    { key: 'doi', label: 'DOI', sortable: true, class: 'text-start', filterable: true },
    { key: 'title', label: 'Title', sortable: true, class: 'text-start', filterable: true },
    { key: 'journal', label: 'Journal', sortable: true, class: 'text-start', filterable: true },
    { key: 'date', label: 'Date', sortable: true, class: 'text-start', filterable: true },
    { key: 'score', label: 'Score', sortable: true, class: 'text-end', filterable: true },
    { key: 'gene_symbols', label: 'Genes', sortable: true, class: 'text-start', filterable: true },
    { key: 'text_hl', label: 'Text HL', sortable: true, class: 'text-start', filterable: true },
    { key: 'details', label: 'Details', sortable: false, class: 'text-center' },
  ];
}

/** Literal download filename for the Excel export (regression-guarded). */
export const PUBTATOR_TABLE_XLSX_FILENAME = 'publications.xlsx';

export interface UsePubtatorPublicationTableProps {
  sortInput?: string;
  filterInput?: string | null;
  pageAfterInput?: string;
  pageSizeInput?: number;
  fspecInput?: string;
}

export function usePubtatorPublicationTable(props: UsePubtatorPublicationTableProps) {
  const { makeToast } = useToast();
  const colorAndSymbols = useColorAndSymbols();
  const text = useText();

  const fields = ref<PubtatorTableField[]>(defaultPubtatorTableFields());
  const fields_details = ref<unknown[]>([]);

  const table = useCursorTable<PubtatorFilter, PubtatorTableResponse>({
    inputs: props,
    createFilter: createEmptyPubtatorFilter,
    defaultSort: { key: 'search_id', order: 'asc' },
    makeToast,
    debounceMs: 0,
    // This table never wrote its state to the address bar; it only offers links.
    syncUrl: () => false,
    fetchPage: ({ sort, filter, pageAfter, pageSize }) =>
      listPubtatorTable({
        sort,
        filter,
        page_after: String(pageAfter),
        page_size: String(pageSize),
        fields: props.fspecInput,
      }),
    onMeta: (meta) => {
      if (Array.isArray(meta.fspec)) fields.value = mergeFields(meta.fspec as PubtatorTableField[]);
    },
    exportRows: {
      fetch: ({ sort, filter }) =>
        listPubtatorTableXlsx({
          sort,
          filter,
          page_after: '0',
          page_size: 'all',
          fields: props.fspecInput,
        }),
      filename: () => PUBTATOR_TABLE_XLSX_FILENAME,
      errorTitle: 'Error downloading Excel',
    },
  });
  const { items, totalRows, currentPage, perPage } = table;

  /** "Showing 11–20 of 4,200" for the header (the execution time is not user information). */
  const tableSummary = computed(() => {
    const first = (Math.max(currentPage.value, 1) - 1) * perPage.value + 1;
    return formatShowingRange(first, first + items.value.length - 1, totalRows.value);
  });

  // Non-reactive memoization cache for gene_symbols splits (keyed by the raw
  // comma-separated string). markRaw keeps Vue from making it reactive.
  const geneSymbolCache = markRaw(createLruCache<string, string[]>(2000));

  /**
   * Merge a server-supplied fspec into the current field list, forcing
   * `filterable` on every inbound field while preserving locally-known
   * `label`/`selectable`/`class`/`multi_selectable` overrides, and always keeping the
   * `details` row-expansion column pinned at the end.
   */
  function mergeFields(inboundFields: PubtatorTableField[]): PubtatorTableField[] {
    const curated = defaultPubtatorTableFields();
    const merged = inboundFields.map((f) => {
      const existing = fields.value.find((x) => x.key === f.key);
      return {
        ...f,
        // the server label is derived from the key ("Pmid", "Text hl"); keep the curated one
        label: curated.find((c) => c.key === f.key)?.label ?? existing?.label ?? f.label,
        filterable: true,
        selectable: existing?.selectable ?? false,
        class: existing?.class ?? 'text-start',
        multi_selectable: existing?.multi_selectable ?? false,
      };
    });

    const detailsField = fields.value.find((x) => x.key === 'details');
    if (detailsField) {
      merged.push({
        ...detailsField,
        filterable: detailsField.filterable ?? false,
        selectable: detailsField.selectable ?? false,
        multi_selectable: detailsField.multi_selectable ?? false,
      });
    }

    return merged;
  }

  function truncate(str: string, n: number): string {
    return Utils.truncate(str, n);
  }

  /**
   * Parse PubTator annotations. Delegates directly to the shared, memoized
   * parser (no re-implementation) so the preview-slice/length-check callers
   * in the SFC reuse the same bounded module-level cache as every other
   * PubTator consumer.
   */
  const parseAnnotations = parsePubtatorTextMemoized;

  /**
   * Split a comma-separated gene_symbols string into trimmed symbols once
   * (the template uses it ~3x/row). Memoized via a bounded LRU
   * (geneSymbolCache).
   */
  function geneSymbolList(geneSymbols: string | null | undefined): string[] {
    if (!geneSymbols) return [];
    const cached = geneSymbolCache.get(geneSymbols);
    if (cached) return cached;
    const list = geneSymbols
      .split(',')
      .map((g) => g.trim())
      .filter((g) => g !== '');
    geneSymbolCache.set(geneSymbols, list);
    return list;
  }

  return {
    // composable passthroughs (spread for template/vm access parity)
    ...colorAndSymbols,
    ...text,
    ...table,
    // name used by the SFC and its specs
    loadTableData: table.loadData,
    fields,
    fields_details,
    tableSummary,
    geneSymbolCache,
    mergeFields,
    truncate,
    parseAnnotations,
    getSegmentClass,
    geneSymbolList,
    normalizeSelectOptions,
  };
}

export default usePubtatorPublicationTable;
