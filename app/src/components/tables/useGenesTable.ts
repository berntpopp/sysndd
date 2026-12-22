// components/tables/useGenesTable.ts
//
// /Genes table: columns and export. Loading, cursor pagination, filters and URL
// sync come from useCursorTable; the static column/filter config lives in
// geneTableConfig.ts. Gene-list cursors are HGNC symbols (e.g. "ABCA5"), not
// numeric ids.

import { ref } from 'vue';
// Import composables from the barrel so view specs that mock '@/composables'
// (e.g. TablesGenes.spec.ts) intercept these the same way the SFC did.
import { useToast, useColorAndSymbols, useText, useColumnTooltip } from '@/composables';
import { useCursorTable } from '@/composables/useCursorTable';
import type { CursorTableFilter } from '@/composables/useCursorTableState';
import { withReturnTo } from '@/utils/returnNavigation';
import { listGenes, listGenesXlsx, type PaginatedGeneResponse } from '@/api/genes';
import { createTableRequestCoordinator } from '@/utils/tableRequestCoordinator';
import {
  GENE_TABLE_FIELDS,
  GENE_TABLE_DETAIL_FIELDS,
  type GeneTableField,
} from './geneTableConfig';

// Module-level coordinator so it survives component remounts (Vue Router
// remounts this component on URL changes); a per-instance coordinator would
// lose its in-flight/recent-response bookkeeping on every navigation.
const genesRequestCoordinator = createTableRequestCoordinator<PaginatedGeneResponse>();

export type GeneFilter = CursorTableFilter;

// Single source of truth for the empty gene-filter shape (used by both the
// initial filter ref and removeFilters(), avoiding drift between the two).
export function createEmptyGeneFilter(): GeneFilter {
  return {
    any: { content: null, join_char: null, operator: 'contains' },
    entity_id: { content: null, join_char: null, operator: 'contains' },
    symbol: { content: null, join_char: null, operator: 'contains' },
    disease_ontology_name: { content: null, join_char: null, operator: 'contains' },
    disease_ontology_id_version: { content: null, join_char: null, operator: 'contains' },
    hpo_mode_of_inheritance_term_name: { content: null, join_char: ',', operator: 'any' },
    hpo_mode_of_inheritance_term: { content: null, join_char: ',', operator: 'any' },
    ndd_phenotype_word: { content: null, join_char: null, operator: 'contains' },
    category: { content: null, join_char: ',', operator: 'any' },
    entities_count: { content: null, join_char: ',', operator: 'any' },
  };
}

export interface UseGenesTableProps {
  apiEndpoint?: string;
  sortInput?: string;
  filterInput?: string | null;
  pageAfterInput?: string;
  pageSizeInput?: number;
}

export function useGenesTable(props: UseGenesTableProps) {
  const { makeToast } = useToast();
  const colorAndSymbols = useColorAndSymbols();
  const text = useText();
  const { getTooltipText } = useColumnTooltip();

  const fields = ref<GeneTableField[]>([...GENE_TABLE_FIELDS]);
  const fields_details = ref<GeneTableField[]>([...GENE_TABLE_DETAIL_FIELDS]);

  const table = useCursorTable<GeneFilter, PaginatedGeneResponse>({
    inputs: props,
    createFilter: createEmptyGeneFilter,
    defaultSort: { key: 'symbol', order: 'asc' },
    makeToast,
    transport: genesRequestCoordinator,
    fetchPage: ({ sort, filter, pageAfter, pageSize }) =>
      listGenes({ sort, filter, page_after: String(pageAfter), page_size: String(pageSize) }),
    onMeta: (meta) => {
      if (Array.isArray(meta.fspec)) fields.value = meta.fspec as GeneTableField[];
    },
    exportRows: {
      fetch: ({ sort, filter }) =>
        listGenesXlsx({ sort, filter, page_after: '0', page_size: 'all' }),
      filename: () => `sysndd_${props.apiEndpoint ?? 'gene'}_table.xlsx`,
    },
  });

  function withCurrentReturnTo(path: string): string {
    return withReturnTo(path);
  }

  function truncate(str: string, n: number): string {
    return str.length > n ? `${str.substring(0, n - 1)}...` : str;
  }

  return {
    // composable passthroughs (spread for template/vm access parity)
    ...colorAndSymbols,
    ...text,
    ...table,
    getTooltipText,
    fields,
    fields_details,
    withCurrentReturnTo,
    truncate,
  };
}
