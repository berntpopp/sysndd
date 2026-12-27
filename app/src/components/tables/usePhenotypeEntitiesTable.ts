// components/tables/usePhenotypeEntitiesTable.ts
//
// Phenotype-entities search table: phenotype options, selection and AND/OR
// logic. Loading, cursor pagination, filters and URL sync come from
// useCursorTable; the phenotype multi-select toolbar markup lives in
// PhenotypeFilterToolbar.vue.

import { computed, ref } from 'vue';
import { useToast, useColorAndSymbols, useText, useColumnTooltip } from '@/composables';
import { useCursorTable } from '@/composables/useCursorTable';
import Utils from '@/assets/js/utils';
import { withReturnTo } from '@/utils/returnNavigation';
import {
  browsePhenotypeEntities,
  browsePhenotypeEntitiesXlsx,
  type BrowsePhenotypeEntitiesResponse,
} from '@/api/phenotype';
import { listPhenotypes, type PhenotypeRow } from '@/api/list';
import { createTableRequestCoordinator } from '@/utils/tableRequestCoordinator';
import {
  createDefaultPhenotypeFilter,
  phenotypeLogicOperator,
  selectsPhenotype,
  type PhenotypeTableFilter,
} from './phenotypeTableFilters';

const phenotypeEntitiesRequestCoordinator =
  createTableRequestCoordinator<BrowsePhenotypeEntitiesResponse>();

// Module-level cache for the phenotype option list (loaded once, reused
// across remounts) -- mirrors the pre-refactor module-level cache that lived
// directly in TablesPhenotypes.vue.
export type PhenotypeOption = PhenotypeRow;

let modulePhenotypesListCache: PhenotypeOption[] | null = null;
let modulePhenotypesListLoading = false;

export interface UsePhenotypeEntitiesTableProps {
  sortInput?: string;
  filterInput?: string | null;
  pageAfterInput?: string;
  pageSizeInput?: number;
}

const PHENOTYPE_TABLE_FIELDS: Array<Record<string, unknown>> = [
  {
    key: 'entity_id',
    label: 'Entity',
    sortable: true,
    sortDirection: 'desc',
    class: 'text-start',
  },
  {
    key: 'symbol',
    label: 'Gene Symbol',
    sortable: true,
    class: 'text-start',
  },
  {
    key: 'disease_ontology_name',
    label: 'Disease',
    sortable: true,
    class: 'text-start',
  },
  {
    key: 'hpo_mode_of_inheritance_term_name',
    label: 'Inheritance',
    sortable: true,
    class: 'text-start',
  },
  {
    key: 'category',
    label: 'Category',
    sortable: true,
    class: 'text-start',
  },
  {
    key: 'ndd_phenotype_word',
    label: 'NDD',
    sortable: true,
    class: 'text-start',
  },
  {
    key: 'details',
    label: 'Details',
  },
];

const PHENOTYPE_TABLE_FIELDS_DETAILS: Array<Record<string, unknown>> = [
  { key: 'hgnc_id', label: 'HGNC ID', class: 'text-start' },
  {
    key: 'disease_ontology_id_version',
    label: 'Ontology ID version',
    class: 'text-start',
  },
  {
    key: 'disease_ontology_name',
    label: 'Disease ontology name',
    class: 'text-start',
  },
  { key: 'entry_date', label: 'Entry date', class: 'text-start' },
  { key: 'last_update', label: 'Last updated', class: 'text-start' },
];

export function usePhenotypeEntitiesTable(props: UsePhenotypeEntitiesTableProps) {
  const { makeToast } = useToast();
  const colorAndSymbols = useColorAndSymbols();
  const text = useText();
  const { getTooltipText } = useColumnTooltip();

  const phenotypes_options = ref<PhenotypeOption[]>([]);
  const fields = ref<Array<Record<string, unknown>>>([...PHENOTYPE_TABLE_FIELDS]);
  const fields_details = ref<Array<Record<string, unknown>>>([...PHENOTYPE_TABLE_FIELDS_DETAILS]);

  const table = useCursorTable<PhenotypeTableFilter, BrowsePhenotypeEntitiesResponse>({
    inputs: props,
    createFilter: createDefaultPhenotypeFilter,
    defaultSort: { key: 'entity_id', order: 'desc' },
    makeToast,
    transport: phenotypeEntitiesRequestCoordinator,
    canLoad: hasSelectedPhenotypes,
    fetchPage: ({ sort, filter: filterString, pageAfter, pageSize }) =>
      browsePhenotypeEntities({
        sort,
        filter: filterString,
        page_after: pageAfter,
        page_size: String(pageSize),
      }),
    onMeta: (meta) => {
      if (Array.isArray(meta.fspec)) fields.value = meta.fspec as Array<Record<string, unknown>>;
    },
    exportRows: {
      fetch: ({ sort, filter: filterString }) =>
        browsePhenotypeEntitiesXlsx({
          sort,
          filter: filterString,
          page_after: 0,
          page_size: 'all',
        }),
      filename: () => 'phenotype_search.xlsx',
    },
  });
  const { filter, filtered, pageOptions, requestExcel } = table;

  // This table offers 200 rows per page; the shared default stops at 100.
  pageOptions.value = [10, 25, 50, 200];

  // OR mode of the AND/OR switch. The filter's operator is the only record of
  // the mode, so an "any(...)" link opens in OR mode and stays an OR search.
  const checked = computed<boolean>({
    get: () => filter.value.modifier_phenotype_id.operator === phenotypeLogicOperator(true),
    set: (isOr) => {
      filter.value.modifier_phenotype_id.operator = phenotypeLogicOperator(isOr);
    },
  });

  // ── Methods ────────────────────────────────────────────────────────────────
  function withCurrentReturnTo(path: string): string {
    return withReturnTo(path);
  }

  async function loadPhenotypesList(): Promise<void> {
    // Use cached phenotypes list if available (prevents reload on component remount)
    if (modulePhenotypesListCache) {
      phenotypes_options.value = modulePhenotypesListCache;
      return;
    }

    // Prevent duplicate loading if already in progress
    if (modulePhenotypesListLoading) {
      return;
    }

    modulePhenotypesListLoading = true;
    try {
      const response = await listPhenotypes();
      // The typed `listPhenotypes()` helper always returns the
      // `{ links, meta, data }` envelope per W3 spec; consume that shape
      // directly so any future contract drift fails the build instead of
      // being papered over by a fallback.
      const phenotypeData = response.data;
      modulePhenotypesListCache = phenotypeData;
      phenotypes_options.value = phenotypeData;
    } catch (e) {
      makeToast(e, 'Error', 'danger');
    } finally {
      modulePhenotypesListLoading = false;
    }
  }

  // The modifier_phenotype_id content is always managed as a string[] by
  // this table (createDefaultPhenotypeFilter seeds an array, and
  // filterStrToObj only ever parses it back into an array for the
  // any/all operators this field uses). Narrow defensively instead of
  // trusting the broader FilterField union type.
  function phenotypeIdList(): string[] {
    const entry = filter.value.modifier_phenotype_id;
    if (!Array.isArray(entry.content)) {
      entry.content = [];
    }
    return entry.content as string[];
  }

  function hasSelectedPhenotypes(): boolean {
    return phenotypeIdList().length > 0;
  }

  /**
   * Toggle phenotype selection.
   */
  function togglePhenotype(phenotypeId: string): void {
    const ids = phenotypeIdList();
    const index = ids.findIndex((id) => selectsPhenotype(id, phenotypeId));
    if (index === -1) {
      ids.push(phenotypeId);
    } else {
      ids.splice(index, 1);
    }
    filtered();
  }

  /**
   * Clear all selected phenotypes.
   */
  function clearAllPhenotypes(): void {
    filter.value.modifier_phenotype_id.content = [];
    filtered();
  }

  /**
   * Set the logic mode (AND/OR) for phenotype filtering.
   */
  function setLogicMode(isOr: boolean): void {
    checked.value = isOr;
    filtered();
  }

  /**
   * Remove a phenotype from selection.
   */
  function removePhenotype(phenotypeId: string): void {
    const ids = phenotypeIdList();
    const index = ids.indexOf(phenotypeId);
    if (index !== -1) {
      ids.splice(index, 1);
      filtered();
    }
  }

  function requestSelectedExcel(): void {
    if (hasSelectedPhenotypes()) void requestExcel();
  }

  // Function to truncate a string to a specified length. If the string is
  // longer than the specified length, it adds '...' to the end.
  function truncate(str: string, n: number): string {
    return Utils.truncate(str, n);
  }

  // Load the options as early as possible; they do not depend on the DOM.
  void loadPhenotypesList();

  return {
    // composable passthroughs (spread for template/vm access parity)
    ...colorAndSymbols,
    ...text,
    ...table,
    getTooltipText,
    phenotypes_options,
    fields,
    fields_details,
    checked,
    withCurrentReturnTo,
    loadPhenotypesList,
    togglePhenotype,
    clearAllPhenotypes,
    setLogicMode,
    removePhenotype,
    requestSelectedExcel,
    truncate,
  };
}
