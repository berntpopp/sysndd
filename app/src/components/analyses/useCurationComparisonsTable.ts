// src/components/analyses/useCurationComparisonsTable.ts
//
// Columns, the "Definitive in every source" switch and the export of
// AnalysesCurationComparisonsTable.vue. Loading, cursor pagination and filters
// come from useCursorTable. Cursors are gene symbols.

import { computed, ref, type WritableComputedRef } from 'vue';
import { useToast, useColorAndSymbols, useColumnTooltip } from '@/composables';
import { useCursorTable } from '@/composables/useCursorTable';
import {
  browseComparisons,
  browseComparisonsXlsx,
  type BrowseComparisonsResponse,
} from '@/api/comparisons';
import {
  createComparisonFields,
  createComparisonFilter,
  withCuratedComparisonLabels,
  COMPARISON_SOURCE_COLUMNS,
  type ComparisonFilter,
  type ComparisonTableField,
} from './curationComparisonsTableConfig';

export interface UseCurationComparisonsTableProps {
  sortInput?: string;
  filterInput?: string | null;
  pageAfterInput?: string;
  pageSizeInput?: number;
}

const DEFINITIVE = 'Definitive';

export function useCurationComparisonsTable(props: UseCurationComparisonsTableProps) {
  const { makeToast } = useToast();
  const colorAndSymbols = useColorAndSymbols();
  const { getTooltipText } = useColumnTooltip();

  const fields = ref<ComparisonTableField[]>(createComparisonFields());

  const table = useCursorTable<ComparisonFilter, BrowseComparisonsResponse>({
    inputs: props,
    createFilter: createComparisonFilter,
    defaultSort: { key: 'symbol', order: 'asc' },
    makeToast,
    debounceMs: 0,
    // This table never wrote its state to the address bar; it only offers links.
    syncUrl: () => false,
    fetchPage: ({ sort, filter: filterString, pageAfter, pageSize }) =>
      browseComparisons({
        sort,
        filter: filterString,
        page_after: String(pageAfter),
        page_size: String(pageSize),
        definitive_only: String(definitiveOnly.value),
      }),
    onMeta: (meta) => {
      // Keep the backend count facets but re-apply curated source labels
      // ("Sysndd" -> "SysNDD", "Panelapp" -> "PanelApp", ...).
      if (Array.isArray(meta.fspec)) {
        fields.value = withCuratedComparisonLabels(meta.fspec as ComparisonTableField[]);
      }
    },
    exportRows: {
      fetch: ({ sort, filter: filterString }) =>
        browseComparisonsXlsx({
          sort,
          filter: filterString,
          page_after: '0',
          page_size: 'all',
          definitive_only: String(definitiveOnly.value),
        }),
      filename: () => 'curation_comparisons.xlsx',
    },
  });
  const { filter, pageOptions } = table;

  // This table offers 200 rows per page; the shared default stops at 100.
  pageOptions.value = [10, 25, 50, 200];

  const isDefinitive = (content: string | string[] | null): boolean =>
    String(content ?? '') === DEFINITIVE;

  // The switch is a shortcut for the filters of all source columns (`symbol` is a
  // text search). Reading it back from them keeps it right when the filters are
  // cleared, one of them is changed, or they come from a link.
  const definitiveOnly: WritableComputedRef<boolean> = computed({
    get: () => COMPARISON_SOURCE_COLUMNS.every((col) => isDefinitive(filter.value[col].content)),
    set: (enabled) => {
      COMPARISON_SOURCE_COLUMNS.forEach((col) => {
        filter.value[col].content = enabled ? DEFINITIVE : null;
      });
    },
  });

  /** Header text that may wrap: a soft hyphen lets "Gene2Phenotype" break after "Gene2". */
  function headerLabel(label: unknown): string {
    return String(label ?? '').replace(/(\d)(?=[A-Z])/g, '$1\u00AD');
  }

  return {
    ...colorAndSymbols,
    ...table,
    // name used by the SFC and its spec
    loadTableData: table.loadData,
    getTooltipText,
    fields,
    definitiveOnly,
    headerLabel,
  };
}

export default useCurationComparisonsTable;
