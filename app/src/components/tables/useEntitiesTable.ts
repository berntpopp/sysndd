// components/tables/useEntitiesTable.ts
//
// Entities table: columns, export and the per-row disease-mapping lazy fetch.
// Loading, cursor pagination, filters and URL sync come from useCursorTable.
// Static column/filter/detail configuration lives in entityTableConfig.ts.

import { reactive, ref, watch } from 'vue';
import { useToast, useColorAndSymbols, useText, useColumnTooltip } from '@/composables';
import { useCursorTable } from '@/composables/useCursorTable';
import { withReturnTo } from '@/utils/returnNavigation';
import { listEntities, listEntitiesXlsx, type EntityListResponse } from '@/api/entity';
import { getEntityMappings } from '@/api/disease-mappings';
import { createTableRequestCoordinator } from '@/utils/tableRequestCoordinator';
import {
  ENTITY_TABLE_FIELDS,
  ENTITY_TABLE_FIELD_DETAILS,
  ENTITY_SHORT_LABELS,
  createEmptyEntityFilter,
  normalizeEntitySelectOptions,
  type EntityFilter,
  type EntityTableField,
} from './entityTableConfig';

// Module-level request coordinator: survives Vue Router remounts on URL
// change (a remounted instance dedupes against/rejects a stale response from
// a prior instance's in-flight request — see GeneView.spec.ts) and dedupes
// identical concurrent requests within a single instance.
const entitiesRequestCoordinator = createTableRequestCoordinator<EntityListResponse>();

export interface UseEntitiesTableProps {
  apiEndpoint?: string;
  showFilterControls?: boolean;
  showSearchInput?: boolean;
  showPaginationControls?: boolean;
  headerLabel?: string;
  sortInput?: string;
  filterInput?: string | null;
  fieldsInput?: string | null;
  pageAfterInput?: string;
  pageSizeInput?: number;
  fspecInput?: string;
  disableUrlSync?: boolean;
  headingLevel?: number;
}

interface EntityMappingState {
  data: unknown;
  loading: boolean;
  error: Error | null;
}

export function useEntitiesTable(props: UseEntitiesTableProps) {
  const { makeToast } = useToast();
  const colorAndSymbols = useColorAndSymbols();
  const text = useText();
  const { getTooltipText } = useColumnTooltip();

  const fields = ref<EntityTableField[]>([...ENTITY_TABLE_FIELDS]);
  const fields_details: EntityTableField[] = ENTITY_TABLE_FIELD_DETAILS;

  // Embedded callers (GeneView/EntityView) hide the filter dropdowns, so they
  // don't need the global-fspec round-trip. Compact mode pushes the filter to SQL
  // and skips the wasted fspec compute. It changes the response shape
  // (count == count_filtered, no global fspec), so it is part of the request key.
  const isCompact = () => !props.showFilterControls;

  const table = useCursorTable<EntityFilter, EntityListResponse>({
    inputs: props,
    createFilter: createEmptyEntityFilter,
    defaultSort: { key: 'entity_id', order: 'asc' },
    makeToast,
    transport: entitiesRequestCoordinator,
    requestVariant: () => `&compact=${isCompact()}`,
    // The entity request must start within 100 ms of the navigation.
    immediateFirstLoad: true,
    // When embedded (e.g. GeneView), keep the page URL clean.
    syncUrl: () => !props.disableUrlSync,
    fetchPage: ({ sort, filter, pageAfter, pageSize }) =>
      listEntities({
        sort,
        filter,
        page_after: pageAfter,
        page_size: String(pageSize),
        compact: isCompact(),
      }),
    onMeta: (meta) => {
      // Apply short label overrides for mobile-friendly stacked table headers
      if (Array.isArray(meta.fspec)) {
        fields.value = (meta.fspec as EntityTableField[]).map((field) =>
          ENTITY_SHORT_LABELS[field.key]
            ? { ...field, label: ENTITY_SHORT_LABELS[field.key] }
            : field
        );
      }
    },
    exportRows: {
      fetch: ({ sort, filter }) =>
        listEntitiesXlsx({ sort, filter, page_after: 0, page_size: 'all' }),
      filename: () => `sysndd_${props.apiEndpoint || 'entity'}_table.xlsx`,
    },
  });
  const { items } = table;

  // Per-row disease-mapping lazy fetch state.
  const entityMappingsMap = reactive<Record<string, EntityMappingState>>({});

  /** Lazily fetches ontology mappings for an entity and stores the result in entityMappingsMap. */
  async function fetchEntityMappings(entityId: number | string): Promise<void> {
    const key = String(entityId);
    if (!entityMappingsMap[key]) {
      entityMappingsMap[key] = { data: null, loading: false, error: null };
    }
    if (entityMappingsMap[key].data !== null || entityMappingsMap[key].loading) {
      return; // already fetched or in flight
    }
    entityMappingsMap[key].loading = true;
    try {
      entityMappingsMap[key].data = await getEntityMappings(key);
    } catch (e) {
      entityMappingsMap[key].error = e instanceof Error ? e : new Error(String(e));
    } finally {
      entityMappingsMap[key].loading = false;
    }
  }

  /** Returns the current mapping state for an entity id, or a safe default. */
  function getEntityMappingState(entityId: number | string): EntityMappingState {
    return entityMappingsMap[String(entityId)] ?? { data: null, loading: false, error: null };
  }

  // Prune entityMappingsMap when the page changes so map entries don't grow
  // unboundedly. Mirrors the expandedRows pruning in EntitiesMobileRows.vue.
  watch(
    items,
    (currentItems) => {
      const currentKeys = new Set(
        (currentItems as Array<Record<string, unknown>>)
          .map((item) => String(item.entity_id ?? ''))
          .filter(Boolean)
      );
      for (const key of Object.keys(entityMappingsMap)) {
        if (!currentKeys.has(key)) {
          delete entityMappingsMap[key];
        }
      }
    },
    { deep: false }
  );

  // ── Methods ────────────────────────────────────────────────────────────────
  function withCurrentReturnTo(path: string): string {
    return withReturnTo(path);
  }

  /** Normalize select options for BFormSelect. */
  function normalizeSelectOptions(options: unknown): Array<{ value: unknown; text: unknown }> {
    return normalizeEntitySelectOptions(options);
  }

  /**
   * Truncates a string to n chars + ellipsis. Kept distinct from
   * `Utils.truncate`, which reserves 3 chars for the ellipsis instead of 1.
   */
  function truncate(str: string, n: number): string {
    return str.length > n ? `${str.substring(0, n - 1)}...` : str;
  }

  return {
    // composable passthroughs (spread for template/vm access parity)
    ...colorAndSymbols,
    ...text,
    ...table,
    // local state
    fields,
    fields_details,
    entityMappingsMap,
    // computed/helpers
    getTooltipText,
    normalizeSelectOptions,
    truncate,
    withCurrentReturnTo,
    // methods
    fetchEntityMappings,
    getEntityMappingState,
  };
}

export default useEntitiesTable;
