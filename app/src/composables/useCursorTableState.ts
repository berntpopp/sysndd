// composables/useCursorTableState.ts
//
// Sort, filter and page state of a cursor-paginated table, kept in step with the
// URL. It owns the rules every such table has to follow:
//
//  - a changed filter, sort or page size starts again at the first page, because
//    a cursor only points into the result list it came from;
//  - the API knows the first, previous, next and last cursor and nothing else;
//  - the address bar and "copy link" describe the same state.
//
// It does not fetch anything: the table passes `load`. `useCursorTable` adds the
// request handling on top.

import { nextTick, ref, watch, type Ref } from 'vue';
import { isApiError } from '@/api/client';
import type { SortBy, ToastVariant } from '@/types/components';
import useTableData from './useTableData';
import useUrlParsing from './useUrlParsing';
import {
  buildTableQuery,
  buildTableShareUrl,
  copyTextToClipboard,
  normalizeCursor,
  replaceBrowserUrl,
  type TableCursor,
} from '@/utils/tableUrl';

export interface CursorTableFilterField {
  content: string | string[] | null;
  join_char: string | null;
  operator: string;
}

export type CursorTableFilter = Record<string, CursorTableFilterField>;

export type MakeToast = (
  message: unknown,
  title?: string | null,
  variant?: ToastVariant | null
) => void;

/** Initial state, normally taken from the route query. */
export interface CursorTableInputs {
  sortInput?: string | null;
  filterInput?: string | null;
  pageAfterInput?: string | null;
  pageSizeInput?: number;
}

export interface CursorTableStateOptions<F extends CursorTableFilter> {
  inputs: CursorTableInputs;
  createFilter: () => F;
  /** Sort used when no column is selected. */
  defaultSort: SortBy;
  /** (Re)loads the rows for the current state. */
  load: () => unknown;
  makeToast: MakeToast;
  /** Return false for embedded tables that must not write to the page URL. */
  syncUrl?: () => boolean;
  /** Last adjustment of the filter object before it is turned into a string. */
  prepareFilter?: (filter: F) => void;
}

/** Cursor and page position as reported by the last response. */
interface CursorPosition {
  currentPage: number;
  totalPages: number;
  prevItemID: unknown;
  currentItemID: unknown;
  nextItemID: unknown;
  lastItemID: unknown;
}

/**
 * Cursor for a page picked in the pagination control. Only the first, previous,
 * next and last page can be reached; the control offers no other page
 * (`cursor-paging` on TablePaginationControls).
 */
export function cursorForPage(page: number, position: CursorPosition): TableCursor {
  if (page <= 1) return 0;
  if (page === position.totalPages) return normalizeCursor(position.lastItemID);
  if (page > position.currentPage) return normalizeCursor(position.nextItemID);
  if (page < position.currentPage) return normalizeCursor(position.prevItemID);
  return normalizeCursor(position.currentItemID);
}

const sortToString = ({ key, order }: SortBy): string => (order === 'desc' ? '-' : '+') + key;

/** An ascending sort may come without its "+" ("sort=entity_id" in a link). */
const sameSort = (a: string, b: string): boolean =>
  a.trim().replace(/^\+/, '') === b.trim().replace(/^\+/, '');

export function useCursorTableState<F extends CursorTableFilter>(
  options: CursorTableStateOptions<F>
) {
  const { filterObjToStr, filterStrToObj, sortStringToVariables } = useUrlParsing();
  const { inputs } = options;

  const tableData = useTableData({
    pageSizeInput: inputs.pageSizeInput,
    sortInput: inputs.sortInput ?? undefined,
    pageAfterInput: inputs.pageAfterInput ?? undefined,
  });
  const { currentPage, currentItemID, prevItemID, nextItemID, lastItemID } = tableData;
  const { totalRows, executionTime, perPage, sortBy, sort, filter_string } = tableData;

  const filter = ref(options.createFilter()) as Ref<F>;
  const totalPages = ref(0);
  // True until the first load is under way; mutations before that are set-up,
  // not user input, and must not trigger requests or URL updates.
  const isInitializing = ref(true);

  // Serialized form of `filter` that `filter_string` stands for. A link may spell
  // the same filter differently, so `filter_string` keeps the link's text until
  // the user really changes the filter; comparing with it directly would treat
  // the first page change after opening a link as a filter change.
  let appliedFilter = '';

  function serializeFilter(): string {
    options.prepareFilter?.(filter.value);
    return filterObjToStr(filter.value);
  }

  function applyFilter(serialized: string): void {
    appliedFilter = serialized;
    filter_string.value = serialized;
    currentItemID.value = 0;
  }

  /** Takes over sort, filter, cursor and page size from the URL or parent. */
  function hydrate(next: CursorTableInputs): void {
    if (next.sortInput) {
      // An unencoded "+" in a link arrives as a space.
      sort.value = next.sortInput.replace(/^ /, '+');
      sortBy.value = sortStringToVariables(sort.value).sortBy;
    }
    if (next.pageAfterInput !== undefined) {
      currentItemID.value = normalizeCursor(next.pageAfterInput);
    }
    if (next.pageSizeInput) {
      perPage.value = next.pageSizeInput;
    }
    const filterInput = next.filterInput === 'null' ? '' : next.filterInput;
    const emptyFilter = options.createFilter();
    filter.value = filterInput ? (filterStrToObj(filterInput, emptyFilter) as F) : emptyFilter;
    appliedFilter = serializeFilter();
    filter_string.value = filterInput || appliedFilter;
  }

  /** Rebuilds the filter string from the filter object and reloads. */
  function filtered(): void {
    const next = serializeFilter();
    if (next !== appliedFilter) applyFilter(next);
    options.load();
  }

  function removeFilters(): void {
    filter.value = options.createFilter();
    // Applied unconditionally: a link may carry a filter the form cannot show.
    applyFilter(serializeFilter());
    options.load();
  }

  function setFilterField(key: string, value: string | null): void {
    const field = (filter.value as CursorTableFilter)[key];
    if (field) field.content = value;
    filtered();
  }

  function clearFilter(key: string): void {
    setFilterField(key, null);
  }

  /** Also runs on every click into a column filter, so it only acts on real search text. */
  function removeSearch(): void {
    if ((filter.value as CursorTableFilter).any?.content) clearFilter('any');
  }

  function handlePageChange(page: number): void {
    currentItemID.value = cursorForPage(page, {
      currentPage: currentPage.value,
      totalPages: totalPages.value,
      prevItemID: prevItemID.value,
      currentItemID: currentItemID.value,
      nextItemID: nextItemID.value,
      lastItemID: lastItemID.value,
    });
    options.load();
  }

  function handlePerPageChange(newPerPage: number | string): void {
    perPage.value = parseInt(String(newPerPage), 10) || perPage.value;
    currentItemID.value = 0;
    options.load();
  }

  function selectedSort(): string {
    const [selected] = sortBy.value;
    return sortToString(selected?.key ? selected : options.defaultSort);
  }

  function handleSortByOrDescChange(): void {
    sort.value = selectedSort();
    currentItemID.value = 0;
    options.load();
  }

  /** `update:sort-by` of BTable; the watcher below reloads. */
  function handleSortByUpdate(newSortBy: SortBy[]): void {
    sortBy.value = newSortBy;
  }

  /** `update-sort` of GenericTable, which reports key and direction separately. */
  function handleSortUpdate({
    sortBy: key,
    sortDesc,
  }: {
    sortBy: string;
    sortDesc: boolean;
  }): void {
    sortBy.value = [{ key, order: sortDesc ? 'desc' : 'asc' }];
  }

  /** Takes over the paging metadata (`meta[0]`) of a list response. */
  function applyMeta(meta: Record<string, unknown>, isCurrent: () => boolean = () => true): void {
    totalRows.value = Number(meta.totalItems) || 0;
    // BPagination resets its page when the row count changes, so the page number
    // has to follow in the next tick.
    void nextTick(() => {
      if (isCurrent()) currentPage.value = Number(meta.currentPage) || 1;
    });
    totalPages.value = Number(meta.totalPages) || 0;
    prevItemID.value = normalizeCursor(meta.prevItemID);
    currentItemID.value = normalizeCursor(meta.currentItemID);
    nextItemID.value = normalizeCursor(meta.nextItemID);
    lastItemID.value = normalizeCursor(meta.lastItemID);
    executionTime.value = Number(meta.executionTime) || 0;
  }

  /**
   * The row a cursor names can vanish between two visits (data changed, old link);
   * the API then answers 400. Goes back to the first page and returns true, so the
   * table can load once more. Without a cursor the same error is final, so this
   * cannot repeat.
   */
  function dropRejectedCursor(error: unknown): boolean {
    if (currentItemID.value === 0) return false;
    if (!isApiError(error) || error.response?.status !== 400) return false;
    currentItemID.value = 0;
    return true;
  }

  function urlState() {
    return {
      sort: sort.value,
      filter: filter_string.value,
      pageAfter: currentItemID.value,
      pageSize: perPage.value,
    };
  }

  function updateBrowserUrl(): void {
    if (isInitializing.value || options.syncUrl?.() === false) return;
    replaceBrowserUrl(`${window.location.pathname}?${buildTableQuery(urlState())}`);
  }

  async function copyLinkToClipboard(): Promise<void> {
    if (await copyTextToClipboard(buildTableShareUrl(urlState()))) {
      options.makeToast('Link copied to clipboard', 'Info', 'info');
    } else {
      options.makeToast('The link could not be copied to the clipboard.', 'Copy link', 'warning');
    }
  }

  hydrate(inputs);

  // A link or the Back button can change the query of the page that is already
  // open. The table's own URL updates bypass the router, so they never get here.
  watch(
    [
      () => inputs.sortInput,
      () => inputs.filterInput,
      () => inputs.pageAfterInput,
      () => inputs.pageSizeInput,
    ],
    () => {
      hydrate({
        sortInput: inputs.sortInput || sortToString(options.defaultSort),
        filterInput: inputs.filterInput,
        pageAfterInput: inputs.pageAfterInput ?? '0',
        pageSizeInput: inputs.pageSizeInput,
      });
      options.load();
    }
  );

  // Form controls change the filter object directly. A handler that already
  // called filtered() for the same change leaves nothing to do here.
  watch(
    filter,
    () => {
      if (isInitializing.value) return;
      if (serializeFilter() !== appliedFilter) filtered();
    },
    { deep: true }
  );
  watch(
    sortBy,
    () => {
      if (isInitializing.value) return;
      if (!sameSort(selectedSort(), sort.value)) handleSortByOrDescChange();
    },
    { deep: true }
  );

  return {
    ...tableData,
    filterObjToStr,
    filterStrToObj,
    sortStringToVariables,
    filter,
    totalPages,
    isInitializing,
    hydrate,
    filtered,
    removeFilters,
    setFilterField,
    clearFilter,
    removeSearch,
    handlePageChange,
    handlePerPageChange,
    handleSortByOrDescChange,
    handleSortByUpdate,
    handleSortUpdate,
    applyMeta,
    dropRejectedCursor,
    updateBrowserUrl,
    copyLinkToClipboard,
  };
}

export default useCursorTableState;
