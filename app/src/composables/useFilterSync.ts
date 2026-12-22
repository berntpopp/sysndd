// composables/useFilterSync.ts

/**
 * @fileoverview Composable for URL-synced filter state management
 *
 * Provides reactive filter state that automatically syncs with URL query parameters
 * of the address bar. Uses a singleton pattern to share state across all analysis
 * components.
 *
 * Features:
 * - Bidirectional URL sync (changes update URL, URL changes update state)
 * - Typed filter state with proper type coercion
 * - Follows browser back/forward navigation
 * - Active filter count for UI badges
 * - Clear all filters functionality
 *
 * @example
 * ```typescript
 * import { useFilterSync } from '@/composables';
 *
 * // In component setup
 * const {
 *   filterState,
 *   activeFilterCount,
 *   setTab,
 *   setSearch,
 *   setFdr,
 *   setCategory,
 *   setCluster,
 *   clearAllFilters,
 * } = useFilterSync();
 *
 * // Read current state
 * console.log(filterState.value.tab); // 'clusters'
 *
 * // Update state (automatically syncs to URL)
 * setSearch('PKD*');
 * setFdr(0.05);
 * ```
 */

import { computed, reactive, type ComputedRef } from 'vue';
import { replaceBrowserUrl } from '@/utils/tableUrl';

/**
 * Valid tab identifiers for analysis views
 */
export type AnalysisTab = 'clusters' | 'networks' | 'correlation';

/**
 * Filter state structure for analysis views
 */
export interface FilterState {
  /** Currently active analysis tab */
  tab: AnalysisTab;
  /** Wildcard gene search pattern (e.g., PKD*, BRCA?) */
  search: string;
  /** FDR threshold filter (null = no filter) */
  fdr: number | null;
  /** Category filter (GO, KEGG, MONDO, etc.) */
  category: string | null;
  /** Selected cluster ID filter */
  cluster: number | null;
}

/**
 * Return type for the useFilterSync composable
 */
export interface FilterSyncReturn {
  /** Computed reactive filter state derived from URL params */
  filterState: ComputedRef<FilterState>;
  /** Count of active filters (excluding tab) */
  activeFilterCount: ComputedRef<number>;
  /** Set the active analysis tab */
  setTab: (tab: AnalysisTab) => void;
  /** Set the gene search pattern */
  setSearch: (search: string) => void;
  /** Set the FDR threshold filter */
  setFdr: (fdr: number | null) => void;
  /** Set the category filter */
  setCategory: (category: string | null) => void;
  /** Set the cluster ID filter */
  setCluster: (cluster: number | null) => void;
  /** Clear all filters (preserves current tab) */
  clearAllFilters: () => void;
}

// The query parameters this composable owns
const FILTER_PARAMS = ['tab', 'search', 'fdr', 'category', 'cluster'] as const;
type FilterParams = Partial<Record<(typeof FILTER_PARAMS)[number], string>>;

// Valid tab values for type checking
const VALID_TABS: AnalysisTab[] = ['clusters', 'networks', 'correlation'];

/**
 * Validates if a string is a valid analysis tab
 */
function isValidTab(value: string | undefined): value is AnalysisTab {
  return VALID_TABS.includes(value as AnalysisTab);
}

/**
 * Safely parses a string to a float, returning null on failure
 */
function parseFloatSafe(value: string | undefined): number | null {
  if (!value) return null;
  const parsed = parseFloat(value);
  return Number.isFinite(parsed) ? parsed : null;
}

/**
 * Safely parses a string to an integer, returning null on failure
 */
function parseIntSafe(value: string | undefined): number | null {
  if (!value) return null;
  const parsed = parseInt(value, 10);
  return Number.isFinite(parsed) ? parsed : null;
}

const params = reactive<FilterParams>({});

function readUrl(): void {
  const query = new URLSearchParams(window.location.search);
  FILTER_PARAMS.forEach((name) => {
    params[name] = query.get(name) || undefined;
  });
}

/** Changes parameters and the address bar. Other parameters of the page stay as they are. */
function setParams(changes: FilterParams): void {
  Object.assign(params, changes);
  const { pathname, search, hash } = window.location;
  const query = new URLSearchParams(search);
  FILTER_PARAMS.forEach((name) => {
    const value = params[name];
    if (value) query.set(name, value);
    else query.delete(name);
  });
  const text = query.toString();
  replaceBrowserUrl(`${pathname}${text ? `?${text}` : ''}${hash}`);
}

/**
 * Creates the filter sync instance
 * Internal function - not exported directly
 */
function createFilterSync(): FilterSyncReturn {
  /**
   * Computed filter state derived from URL params with type coercion
   * Reads from URL and provides typed access
   */
  const filterState = computed<FilterState>(() => ({
    tab: isValidTab(params.tab) ? params.tab : 'clusters',
    search: params.search || '',
    fdr: parseFloatSafe(params.fdr),
    category: params.category || null,
    cluster: parseIntSafe(params.cluster),
  }));

  /**
   * Count of active filters (excluding tab)
   * Used for displaying badge count in UI
   */
  const activeFilterCount = computed<number>(() => {
    let count = 0;
    if (filterState.value.search) count += 1;
    if (filterState.value.fdr !== null) count += 1;
    if (filterState.value.category) count += 1;
    if (filterState.value.cluster !== null) count += 1;
    return count;
  });

  /**
   * Set the active analysis tab
   */
  const setTab = (tab: AnalysisTab): void => {
    setParams({ tab });
  };

  /**
   * Set the gene search pattern
   * Empty string removes the parameter from URL
   */
  const setSearch = (search: string): void => {
    setParams({ search: search || undefined });
  };

  /**
   * Set the FDR threshold filter
   * Null removes the parameter from URL
   */
  const setFdr = (fdr: number | null): void => {
    setParams({ fdr: fdr?.toString() });
  };

  /**
   * Set the category filter
   * Null or empty string removes the parameter from URL
   */
  const setCategory = (category: string | null): void => {
    setParams({ category: category || undefined });
  };

  /**
   * Set the cluster ID filter
   * Null removes the parameter from URL
   */
  const setCluster = (cluster: number | null): void => {
    setParams({ cluster: cluster?.toString() });
  };

  /**
   * Clear all filters while preserving the current tab
   * Useful for "Reset Filters" button
   */
  const clearAllFilters = (): void => {
    setParams({ search: undefined, fdr: undefined, category: undefined, cluster: undefined });
  };

  return {
    filterState,
    activeFilterCount,
    setTab,
    setSearch,
    setFdr,
    setCategory,
    setCluster,
    clearAllFilters,
  };
}

// Module-level instance for singleton pattern
// Ensures all components share the same filter state
let filterSyncInstance: FilterSyncReturn | null = null;

/**
 * Composable for URL-synced filter state management
 *
 * Uses a singleton pattern to ensure all analysis components share
 * the same filter state. The first call creates the instance,
 * subsequent calls return the same instance.
 *
 * @returns Filter state and control functions
 */
export function useFilterSync(): FilterSyncReturn {
  if (!filterSyncInstance) {
    filterSyncInstance = createFilterSync();
    // Never removed: the instance outlives the component that asked for it first.
    window.addEventListener('popstate', readUrl);
  }
  // The router may have changed the address since the last page used this.
  readUrl();
  return filterSyncInstance;
}

/**
 * Reset the singleton instance (for testing purposes)
 * @internal
 */
export function resetFilterSyncInstance(): void {
  window.removeEventListener('popstate', readUrl);
  filterSyncInstance = null;
}

export default useFilterSync;
