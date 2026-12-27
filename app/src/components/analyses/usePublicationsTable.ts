// src/components/analyses/usePublicationsTable.ts
//
// Columns and export of PublicationsNDDTable.vue. Loading, cursor pagination,
// filters and URL sync come from useCursorTable; formatting stays delegated to
// publicationsTableFormatters.ts. Cursors are PMIDs (e.g. "PMID:12345678").

import { ref, type Ref } from 'vue';
import { useToast, useColorAndSymbols, useText } from '@/composables';
import { useCursorTable } from '@/composables/useCursorTable';
import Utils from '@/assets/js/utils';
import { normalizeSelectOptions } from '@/utils/selectOptions';
import {
  getPubMedUrl,
  formatDate,
  formatAuthors,
  parseKeywords,
  type PublicationTableField,
} from './publicationsTableFormatters';
import {
  listPublications,
  listPublicationsXlsx,
  type PublicationListResponse,
  type PublicationRecord,
} from '@/api/publication';
import { createTableRequestCoordinator } from '@/utils/tableRequestCoordinator';

// Module-level request coordinator (survives Vue Router remounts on URL change).
// Dedupes identical concurrent requests and (via isCurrent) drops a response
// once it is stale, so an older in-flight request can never overwrite state
// after a newer, different query has superseded it.
const publicationsRequestCoordinator = createTableRequestCoordinator<PublicationListResponse>();

export interface UsePublicationsTableProps {
  apiEndpoint?: string;
  showFilterControls?: boolean;
  showPaginationControls?: boolean;
  headerLabel?: string;
  sortInput?: string;
  filterInput?: string | null;
  fieldsInput?: string | null;
  pageAfterInput?: string;
  pageSizeInput?: number;
  fspecInput?: string;
}

export interface PublicationFilterEntry {
  content: string | null;
  join_char: string | null;
  operator: string;
}
export type PublicationFilter = Record<string, PublicationFilterEntry>;

/** Single source of truth for the empty publications-filter shape. */
function createEmptyPublicationFilter(): PublicationFilter {
  return {
    any: { content: null, join_char: null, operator: 'contains' },
    publication_id: { content: null, join_char: null, operator: 'contains' },
    Title: { content: null, join_char: null, operator: 'contains' },
    Journal: { content: null, join_char: null, operator: 'contains' },
    Publication_date: { content: null, join_char: null, operator: 'contains' },
  };
}

export function usePublicationsTable(props: UsePublicationsTableProps) {
  const { makeToast } = useToast();
  const colorAndSymbols = useColorAndSymbols();
  const text = useText();

  // Table columns
  const filterableCol = { sortable: true, class: 'text-start', filterable: true };
  const fields = ref<PublicationTableField[]>([
    { key: 'publication_id', label: 'PMID', sortDirection: 'asc', ...filterableCol },
    { key: 'Title', label: 'Title', ...filterableCol },
    { key: 'Publication_date', label: 'Date', ...filterableCol },
    { key: 'Journal', label: 'Journal', ...filterableCol },
    { key: 'details', label: 'Details', class: 'text-center' },
  ]);
  // Detail fields shown in expandable row view (static, never reassigned)
  const fields_details = [
    { key: 'Abstract', label: 'Abstract', class: 'text-start' },
    { key: 'Lastname', label: 'Authors (Last names)', class: 'text-start' },
    { key: 'Firstname', label: 'Authors (First names)', class: 'text-start' },
    { key: 'Keywords', label: 'Keywords', class: 'text-start' },
  ];

  const table = useCursorTable<PublicationFilter, PublicationListResponse>({
    inputs: props,
    createFilter: createEmptyPublicationFilter,
    defaultSort: { key: 'publication_id', order: 'asc' },
    makeToast,
    transport: publicationsRequestCoordinator,
    fetchPage: ({ sort, filter, pageAfter, pageSize }) =>
      listPublications({
        sort,
        filter,
        page_after: String(pageAfter),
        page_size: String(pageSize),
        fields: props.fspecInput,
      }),
    onMeta: (meta) => {
      if (Array.isArray(meta.fspec)) applyFieldSpec(meta.fspec as PublicationTableField[]);
    },
    exportRows: {
      fetch: ({ sort, filter }) =>
        listPublicationsXlsx({
          sort,
          filter,
          page_after: '0',
          page_size: 'all',
          fields: props.fspecInput,
        }),
      filename: () => 'publications.xlsx',
      errorTitle: 'Error downloading Excel',
    },
  });
  const items = table.items as unknown as Ref<PublicationRecord[]>;

  /** Takes over the server's columns, limited to the ones shown in the table. */
  function applyFieldSpec(fspec: PublicationTableField[]): void {
    const visibleKeys = ['publication_id', 'Title', 'Publication_date', 'Journal'];
    const shortLabels: Record<string, string> = {
      publication_id: 'PMID',
      Publication_date: 'Date',
    };
    fields.value = [
      ...fspec
        .filter((f) => visibleKeys.includes(f.key))
        .map((f) => ({ ...f, label: shortLabels[f.key] || f.label, class: 'text-start' })),
      { key: 'details', label: 'Details', class: 'text-center', sortable: false },
    ];
  }

  /** Shortens text to n chars + ellipsis, from utils.js. */
  function truncate(str: string, n: number): string {
    return Utils.truncate(str, n);
  }

  return {
    // composable passthroughs (spread for template/vm access parity)
    ...colorAndSymbols,
    ...text,
    ...table,
    items,
    fields,
    fields_details,
    truncate,
    getPubMedUrl,
    formatDate,
    normalizeSelectOptions,
    formatAuthors,
    parseKeywords,
  };
}
