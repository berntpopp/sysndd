// views/admin/composables/useOntologyAdminTable.ts
//
// Edit modal, active-filter labels and Excel export of the Admin "Manage
// Ontology" (VariO variant-ontology) table. Loading, cursor pagination, filters
// and URL sync come from useCursorTable; the static column/filter/select config
// lives in ontologyTableConfig.ts. Cursors are VariO ids (e.g. "VariO:0026").
//
// This is an admin curation-metadata surface (see AGENTS.md "Admin curation
// metadata vocabularies"). Every network call goes through the typed
// `@/api/ontology` client.

import { computed, ref, type Ref } from 'vue';
import useToast from '@/composables/useToast';
import { useCursorTable } from '@/composables/useCursorTable';
import { useExcelExport } from '@/composables/useExcelExport';
import {
  listVariantOntology,
  updateVariantOntology,
  type VariantOntologyRow,
  type VariantOntologyListResponse,
  type UpdateVariantOntologyRequest,
} from '@/api/ontology';
import { warnAboutCutExport } from '@/utils/exportLimit';
import { createTableRequestCoordinator } from '@/utils/tableRequestCoordinator';
import {
  ONTOLOGY_TABLE_FIELDS,
  ONTOLOGY_ACTIVE_FILTER_OPTIONS,
  ONTOLOGY_OBSOLETE_FILTER_OPTIONS,
  ONTOLOGY_MOBILE_SORT_OPTIONS,
  ONTOLOGY_EXPORT_HEADERS,
  createEmptyOntologyFilter,
  type OntologyTableField,
  type OntologyFilter,
} from '../ontologyTableConfig';

// Module-level request coordinator (survives Vue Router remounts on URL
// change). Dedupes identical concurrent requests, serves a short recent
// cache, and (via isCurrent) drops stale responses — see
// useGenesTable.ts/useEntitiesTable.ts for the same pattern.
const ontologyRequestCoordinator = createTableRequestCoordinator<VariantOntologyListResponse>();

export interface OntologyActiveFilterEntry {
  key: string;
  label: string;
  value: string;
}

export function useOntologyAdminTable() {
  const { makeToast } = useToast();
  const { isExporting: isWritingExcel, exportToExcel } = useExcelExport();
  const isFetchingExport = ref(false);
  const isExporting = computed(() => isFetchingExport.value || isWritingExcel.value);

  const urlParams = new URLSearchParams(window.location.search);
  const table = useCursorTable<OntologyFilter, VariantOntologyListResponse>({
    inputs: {
      sortInput: urlParams.get('sort') || '+vario_id',
      filterInput: urlParams.get('filter'),
      pageAfterInput: urlParams.get('page_after') ?? '0',
      pageSizeInput: parseInt(urlParams.get('page_size') ?? '', 10) || 25,
    },
    createFilter: createEmptyOntologyFilter,
    defaultSort: { key: 'vario_id', order: 'asc' },
    makeToast,
    transport: ontologyRequestCoordinator,
    fetchPage: ({ sort: sortString, filter: filterString, pageAfter, pageSize }) =>
      listVariantOntology({
        sort: sortString,
        filter: filterString,
        page_after: pageAfter,
        page_size: pageSize,
      }),
  });
  const { sort, sortBy, filter, filter_string, currentItemID, loadData } = table;
  const ontologies = table.items as Ref<VariantOntologyRow[]>;

  // ── Local state ──────────────────────────────────────────────────────────
  const fields = ref<OntologyTableField[]>([...ONTOLOGY_TABLE_FIELDS]);
  const mobileSortOptions = ONTOLOGY_MOBILE_SORT_OPTIONS;
  const activeFilterOptions = ONTOLOGY_ACTIVE_FILTER_OPTIONS;
  const obsoleteFilterOptions = ONTOLOGY_OBSOLETE_FILTER_OPTIONS;

  // Modal visibility state - Bootstrap-Vue-Next uses v-model pattern.
  const showEditModal = ref(false);
  const ontologyToEdit = ref<Partial<VariantOntologyRow>>({});

  // ── Computed ───────────────────────────────────────────────────────────
  const mobileSortValue = computed<string>({
    get() {
      return sort.value || '+vario_id';
    },
    set(value: string) {
      const sort_object = table.sortStringToVariables(value);
      sortBy.value = sort_object.sortBy;
      sort.value = value;
      currentItemID.value = 0;
      loadData();
    },
  });

  const hasActiveFilters = computed<boolean>(() =>
    Object.values(filter.value).some((f) => f.content !== null && f.content !== '')
  );

  const activeFilters = computed<OntologyActiveFilterEntry[]>(() => {
    const filters: OntologyActiveFilterEntry[] = [];
    if (filter.value.any.content) {
      filters.push({ key: 'any', label: 'Search', value: String(filter.value.any.content) });
    }
    if (filter.value.is_active.content !== null) {
      filters.push({
        key: 'is_active',
        label: 'Status',
        value: filter.value.is_active.content === '1' ? 'Active' : 'Inactive',
      });
    }
    if (filter.value.obsolete.content !== null) {
      filters.push({
        key: 'obsolete',
        label: 'Terms',
        value: filter.value.obsolete.content === '1' ? 'Obsolete' : 'Current',
      });
    }
    return filters;
  });

  // ── Methods ────────────────────────────────────────────────────────────

  /** Client-side Excel export of all terms that match the current filter. */
  async function handleExport(): Promise<void> {
    isFetchingExport.value = true;
    const matchingRows = table.totalRows.value;
    try {
      const { data } = await listVariantOntology({
        sort: sort.value,
        filter: filter_string.value,
        page_after: 0,
        page_size: 'all',
      });
      await exportToExcel(data as unknown as Array<Record<string, unknown>>, {
        filename: `ontology_export_${new Date().toISOString().split('T')[0]}`,
        sheetName: 'Ontology',
        headers: ONTOLOGY_EXPORT_HEADERS,
      });
      warnAboutCutExport(matchingRows, makeToast);
    } catch (e) {
      makeToast(e, 'Export failed', 'danger');
    } finally {
      isFetchingExport.value = false;
    }
  }

  /** Opens the edit modal with the selected ontology data (deep copy to prevent direct mutation). */
  function editOntology(item: VariantOntologyRow): void {
    ontologyToEdit.value = JSON.parse(JSON.stringify(item)) as VariantOntologyRow;
    showEditModal.value = true;
  }

  /** Updates the ontology data via the API. */
  async function updateOntologyData(): Promise<void> {
    try {
      const data = await updateVariantOntology({
        ontology_details:
          ontologyToEdit.value as unknown as UpdateVariantOntologyRequest['ontology_details'],
      });
      makeToast(data.message, 'Success', 'success');
      // Update the ontology in the local state.
      const index = ontologies.value.findIndex((o) => o.vario_id === ontologyToEdit.value.vario_id);
      if (index !== -1) {
        ontologies.value.splice(index, 1, { ...ontologyToEdit.value } as VariantOntologyRow);
      }
      // Close the modal after successful update.
      showEditModal.value = false;
      // Reset the ontologyToEdit object.
      ontologyToEdit.value = {};
    } catch (e) {
      makeToast(e, 'Error', 'danger');
    }
  }

  return {
    // table state and handlers (spread for template/vm access parity)
    ...table,
    // the header reports the whole sort array (`update:sort-by`)
    handleSortUpdate: table.handleSortByUpdate,
    isExporting,
    exportToExcel,
    // local state
    ontologies,
    fields,
    mobileSortOptions,
    showEditModal,
    ontologyToEdit,
    // computed
    mobileSortValue,
    activeFilterOptions,
    obsoleteFilterOptions,
    hasActiveFilters,
    activeFilters,
    // methods
    handleExport,
    editOntology,
    updateOntologyData,
  };
}

export default useOntologyAdminTable;
