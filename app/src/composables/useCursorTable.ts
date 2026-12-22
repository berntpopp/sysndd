// composables/useCursorTable.ts
//
// Complete behaviour of a table that reads a cursor-paginated list endpoint:
// the shared state of `useCursorTableState` plus loading, stale-response
// protection and the Excel export. A table supplies its filter fields, its typed
// API calls and what to do with the column metadata.

import { nextTick, onBeforeUnmount, onMounted, ref } from 'vue';
import { useUiStore } from '@/stores/ui';
import { isApiError } from '@/api/client';
import { downloadBlob } from '@/utils/downloadBlob';
import {
  createDirectTableTransport,
  createTableRequestOwner,
  type TableRequestTransport,
} from '@/utils/tableRequestCoordinator';
import type { TableCursor } from '@/utils/tableUrl';
import {
  useCursorTableState,
  type CursorTableFilter,
  type CursorTableStateOptions,
} from './useCursorTableState';

export interface CursorTableQuery {
  sort: string;
  filter: string;
  pageAfter: TableCursor;
  pageSize: number;
}

/** The `{ data, meta }` envelope of the list endpoints; `meta` has one row. */
export interface CursorTableResponse {
  data?: unknown;
  meta?: unknown;
}

export interface CursorTableOptions<
  F extends CursorTableFilter,
  R extends CursorTableResponse,
> extends Omit<CursorTableStateOptions<F>, 'load'> {
  fetchPage: (query: CursorTableQuery) => Promise<R>;
  /** Receives `meta[0]` of every applied response, e.g. to take over the columns. */
  onMeta?: (meta: Record<string, unknown>) => void;
  /** Module-level coordinator, so a remounted table can reuse a running request. */
  transport?: TableRequestTransport<R>;
  /** Anything besides the query that changes the response; part of the request key. */
  requestVariant?: () => string;
  /** Delay that merges several triggers of one user action. 0 loads at once. */
  debounceMs?: number;
  /** Skip the debounce for the first load, which decides the first paint. */
  immediateFirstLoad?: boolean;
  /** Return false when there is nothing to ask for; the table is then emptied. */
  canLoad?: () => boolean;
  onBeforeLoad?: () => void;
  loadErrorTitle?: string;
  /** Excel export of all rows that match the current filter. */
  exportRows?: {
    fetch: (query: Pick<CursorTableQuery, 'sort' | 'filter'>) => Promise<Blob>;
    filename: () => string;
    onSuccess?: () => void;
    errorTitle?: string;
  };
}

/** The API answers 400 when `page_after` names a row that is not in the list. */
const isBadRequest = (error: unknown): boolean =>
  isApiError(error) && error.response?.status === 400;

export function useCursorTable<F extends CursorTableFilter, R extends CursorTableResponse>(
  options: CursorTableOptions<F, R>
) {
  const requestConsumer = {};
  const requestOwner = createTableRequestOwner();
  const transport = options.transport ?? createDirectTableTransport<R>();
  const debounceMs = options.debounceMs ?? 50;
  const loadDataDebounceTimer = ref<ReturnType<typeof setTimeout> | null>(null);

  const state = useCursorTableState<F>({ ...options, load: loadData });
  const { items, totalRows, currentItemID, perPage, sort, filter_string } = state;
  const { isBusy, loading, downloading, isInitializing } = state;

  function clearDebounce(): void {
    if (loadDataDebounceTimer.value) clearTimeout(loadDataDebounceTimer.value);
    loadDataDebounceTimer.value = null;
  }

  function loadData(): void {
    if (requestOwner.isDisposed()) return;
    if (debounceMs <= 0 || options.canLoad?.() === false) {
      loadDataImmediate();
      return;
    }
    // The intent starts now, not after the delay: a response still under way for
    // the previous state must not be applied in between.
    const intent = requestOwner.beginIntent();
    clearDebounce();
    loadDataDebounceTimer.value = setTimeout(() => {
      loadDataDebounceTimer.value = null;
      void doLoadData(intent);
    }, debounceMs);
  }

  function loadDataImmediate(): void {
    if (requestOwner.isDisposed()) return;
    clearDebounce();
    void doLoadData(requestOwner.beginIntent());
  }

  function clearRows(): void {
    items.value = [];
    totalRows.value = 0;
    isBusy.value = false;
    loading.value = false;
  }

  async function doLoadData(intent = requestOwner.beginIntent()): Promise<void> {
    const isCurrentIntent = () => requestOwner.isCurrent(intent);
    if (!isCurrentIntent()) return;
    if (options.canLoad?.() === false) {
      clearRows();
      return;
    }

    const requestKey = () =>
      `sort=${sort.value}&filter=${filter_string.value}&page_after=${currentItemID.value}` +
      `&page_size=${perPage.value}${options.requestVariant?.() ?? ''}`;

    isBusy.value = true;
    options.onBeforeLoad?.();

    const result = await transport.request({
      consumer: requestConsumer,
      params: requestKey(),
      fetcher: () =>
        options.fetchPage({
          sort: sort.value,
          filter: filter_string.value,
          pageAfter: currentItemID.value,
          pageSize: perPage.value,
        }),
      apply: (data, source) => {
        applyApiResponse(data, isCurrentIntent);
        // Only after success: writing the URL while the request runs could
        // remount the table. A cached or shared response left the URL correct.
        if (source === 'network') state.updateBrowserUrl();
      },
      onError: handleLoadError,
      isCurrent: (params) => isCurrentIntent() && requestKey() === params,
    });

    if (result.handled && isCurrentIntent()) {
      isBusy.value = false;
      loading.value = false;
    }
  }

  function handleLoadError(error: unknown): void {
    // The row a cursor names can vanish between two visits (data changed, old
    // link). Start over once from the first page; without a cursor the same
    // error is final, so this cannot repeat.
    if (isBadRequest(error) && currentItemID.value !== 0) {
      currentItemID.value = 0;
      loadDataImmediate();
      return;
    }
    options.makeToast(error, options.loadErrorTitle ?? 'Error', 'danger');
  }

  /** Applies a list response: rows, paging, and the table's own column metadata. */
  function applyApiResponse(data: R, isCurrent: () => boolean = () => true): void {
    items.value = Array.isArray(data.data) ? data.data : [];
    const meta = Array.isArray(data.meta) ? data.meta[0] : undefined;
    if (meta) {
      state.applyMeta(meta as Record<string, unknown>, isCurrent);
      options.onMeta?.(meta as Record<string, unknown>);
    }
    useUiStore().requestScrollbarUpdate();
  }

  async function requestExcel(): Promise<void> {
    const { exportRows } = options;
    if (!exportRows || downloading.value) return;
    downloading.value = true;
    try {
      const blob = await exportRows.fetch({ sort: sort.value, filter: filter_string.value });
      downloadBlob(blob, exportRows.filename());
      exportRows.onSuccess?.();
    } catch (error) {
      options.makeToast(error, exportRows.errorTitle ?? 'Error', 'danger');
    } finally {
      downloading.value = false;
    }
  }

  onMounted(() => {
    void nextTick(() => {
      if (requestOwner.isDisposed()) return;
      if (options.immediateFirstLoad) loadDataImmediate();
      else loadData();
      void nextTick(() => {
        if (!requestOwner.isDisposed()) isInitializing.value = false;
      });
    });
  });

  onBeforeUnmount(() => {
    requestOwner.dispose();
    clearDebounce();
  });

  return {
    ...state,
    loadDataDebounceTimer,
    loadData,
    loadDataImmediate,
    doLoadData,
    applyApiResponse,
    requestExcel,
  };
}

export default useCursorTable;
