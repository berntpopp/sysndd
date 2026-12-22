// components/tables/useLogTable.ts
//
// Detail drawer, delete and export orchestration for the audit-log table. Extracted from TablesLogs.vue so the
// SFC stays a thin shell (the view-logic lives here, the toolbar markup lives in
// LogFilterToolbar.vue). Loading, cursor pagination, filters and URL sync come
// from useCursorTable.

import { computed, onMounted, ref } from 'vue';
// Import composables from the barrel so view specs that mock '@/composables'
// (e.g. TablesLogs.spec.ts) intercept these the same way the SFC did.
import { useToast, useColorAndSymbols, useText } from '@/composables';
import { useCursorTable } from '@/composables/useCursorTable';
import Utils from '@/assets/js/utils';
import {
  formatAbsoluteLogTime,
  formatLogDate,
  formatLogDuration,
  formatRelativeLogTime,
  getLogDurationClass,
  getLogMethodVariant,
  getLogStatusVariant,
} from './logTableFormatters';
import { extractApiErrorMessage } from '@/utils/api-errors';
import {
  listLogs,
  listLogsXlsx,
  deleteLogs as deleteLogsApi,
  type LogListResponse,
} from '@/api/logging';
import { listUsersByRole } from '@/api/user';
import { createTableRequestCoordinator } from '@/utils/tableRequestCoordinator';
import {
  LOG_TABLE_FIELDS,
  LOG_METHOD_OPTIONS,
  LOG_STATUS_OPTIONS,
  LOG_MOBILE_SORT_OPTIONS,
} from './logTableConfig';

const logRequestCoordinator = createTableRequestCoordinator<LogListResponse>();

export interface LogFilterField {
  content: string | null;
  join_char: string | null;
  operator: string;
}

export type LogFilter = Record<string, LogFilterField>;

// Single source of truth for the empty log-filter shape (used by both the
// initial filter ref and removeFilters() to avoid drift between the two).
export function createEmptyLogFilter(): LogFilter {
  return {
    any: { content: null, join_char: null, operator: 'contains' },
    id: { content: null, join_char: null, operator: 'contains' },
    timestamp: { content: null, join_char: null, operator: 'contains' },
    address: { content: null, join_char: null, operator: 'contains' },
    agent: { content: null, join_char: null, operator: 'contains' },
    host: { content: null, join_char: null, operator: 'contains' },
    user: { content: null, join_char: null, operator: 'contains' },
    request_method: { content: null, join_char: ',', operator: 'contains' },
    path: { content: null, join_char: ',', operator: 'contains' },
    query: { content: null, join_char: null, operator: 'contains' },
    post: { content: null, join_char: ',', operator: 'contains' },
    status: { content: null, join_char: ',', operator: 'contains' },
    duration: { content: null, join_char: ',', operator: 'contains' },
    file: { content: null, join_char: ',', operator: 'contains' },
    modified: { content: null, join_char: ',', operator: 'contains' },
  };
}

export interface UseLogTableProps {
  apiEndpoint?: string;
  sortInput?: string;
  filterInput?: string | null;
  pageAfterInput?: string;
  pageSizeInput?: number;
}

interface LogRow {
  id: number;
  [key: string]: unknown;
}

export function useLogTable(props: UseLogTableProps) {
  const { makeToast } = useToast();
  const colorAndSymbols = useColorAndSymbols();
  const text = useText();

  // ── Local state (was data()) ─────────────────────────────────────────────
  const user_options = ref<Array<{ value: string; text: string }>>([]);
  const method_options = LOG_METHOD_OPTIONS;
  const showLogDetail = ref(false);
  const selectedLog = ref<LogRow | null>(null);
  const selectedLogIndex = ref(-1);
  const fields = ref<Array<Record<string, unknown>>>([...LOG_TABLE_FIELDS]);
  const fields_details = ref<unknown[]>([]);
  const status_options = LOG_STATUS_OPTIONS;
  const mobileSortOptions = LOG_MOBILE_SORT_OPTIONS;
  const showDeleteModal = ref(false);
  const deleteMode = ref('all'); // 'all', '3', '7', '14', '30' (days)
  const isDeleting = ref(false);
  // Large exports are gated behind a confirmation modal (replaces window.confirm).
  const showExportModal = ref(false);
  const LARGE_EXPORT_THRESHOLD = 30000;

  const table = useCursorTable<LogFilter, LogListResponse>({
    inputs: props,
    createFilter: createEmptyLogFilter,
    defaultSort: { key: 'id', order: 'desc' },
    makeToast,
    transport: logRequestCoordinator,
    loadErrorTitle: 'Error loading logs',
    fetchPage: ({ sort: sortString, filter: filterString, pageAfter, pageSize }) =>
      listLogs({
        sort: sortString,
        filter: filterString,
        page_after: pageAfter,
        page_size: pageSize,
      }),
    onMeta: (meta) => {
      // Apply fspec from API for column filters (like TablesEntities)
      const fspec = meta.fspec as { fspec?: Array<Record<string, unknown>> } | undefined;
      if (fspec?.fspec) fields.value = fspec.fspec;
    },
    exportRows: {
      fetch: ({ sort: sortString, filter: filterString }) =>
        listLogsXlsx({ page_after: 0, page_size: 'all', filter: filterString, sort: sortString }),
      filename: () => `sysndd_audit_logs_${new Date().toISOString().split('T')[0]}.xlsx`,
      onSuccess: () =>
        makeToast(`Exported ${totalRows.value} log entries`, 'Export Complete', 'success'),
      errorTitle: 'Export failed',
    },
  });
  const { items, totalRows, currentItemID, sortBy, sort, filter, loadData } = table;

  // ── Computed (was computed) ──────────────────────────────────────────────
  const mobileSortValue = computed<string>({
    get() {
      return sort.value || '-id';
    },
    set(value: string) {
      const sort_object = table.sortStringToVariables(value);
      sortBy.value = sort_object.sortBy;
      sort.value = value;
      currentItemID.value = 0;
      loadData();
    },
  });
  const canNavigatePrev = computed(() => selectedLogIndex.value > 0);
  const canNavigateNext = computed(() => selectedLogIndex.value < items.value.length - 1);
  const hasActiveFilters = computed(() =>
    Object.values(filter.value).some((f) => f.content !== null && f.content !== '')
  );
  const activeFilters = computed(() => {
    const filters: Array<{ key: string; label: string; value: string }> = [];
    if (filter.value.any.content) {
      filters.push({ key: 'any', label: 'Search', value: filter.value.any.content });
    }
    if (filter.value.user.content) {
      filters.push({ key: 'user', label: 'User', value: filter.value.user.content });
    }
    if (filter.value.request_method.content) {
      filters.push({
        key: 'request_method',
        label: 'Method',
        value: filter.value.request_method.content,
      });
    }
    if (filter.value.status.content) {
      filters.push({ key: 'status', label: 'Status', value: filter.value.status.content });
    }
    if (filter.value.path.content) {
      filters.push({ key: 'path', label: 'Path', value: filter.value.path.content });
    }
    return filters;
  });
  const removeFiltersButtonVariant = computed(() =>
    hasActiveFilters.value ? 'outline-danger' : 'outline-secondary'
  );
  const removeFiltersButtonTitle = computed(() =>
    hasActiveFilters.value ? 'Clear all filters' : 'No active filters'
  );

  // ── Methods ────────────────────────────────────────────────────────────────
  function handleRowClick(row: LogRow): void {
    selectedLog.value = row;
    selectedLogIndex.value = items.value.findIndex((item) => (item as LogRow).id === row.id);
    showLogDetail.value = true;
  }
  function navigateToPreviousLog(): void {
    if (selectedLogIndex.value > 0) {
      selectedLogIndex.value -= 1;
      selectedLog.value = items.value[selectedLogIndex.value] as LogRow;
    }
  }
  function navigateToNextLog(): void {
    if (selectedLogIndex.value < items.value.length - 1) {
      selectedLogIndex.value += 1;
      selectedLog.value = items.value[selectedLogIndex.value] as LogRow;
    }
  }

  async function loadUserList(): Promise<void> {
    try {
      const data = await listUsersByRole();
      user_options.value = data.map((item: { user_name: string; user_role: string }) => ({
        value: item.user_name,
        text: `${item.user_name} (${item.user_role})`,
      }));
    } catch (_e) {
      makeToast('Failed to load user list', 'Error', 'danger');
    }
  }

  // Entry point bound to the toolbar's export button. Large exports open a
  // confirmation modal (the app's modal language) before downloading; smaller
  // exports proceed directly.
  function requestExcel(): void | Promise<void> {
    if (totalRows.value > LARGE_EXPORT_THRESHOLD) {
      showExportModal.value = true;
      return undefined;
    }
    return doExportExcel();
  }

  // Confirmed by the export modal (or reached directly for small exports).
  function doExportExcel(): Promise<void> {
    showExportModal.value = false;
    return table.requestExcel();
  }

  function truncate(str: string, n: number): string {
    return Utils.truncate(str, n);
  }
  function formatDate(dateStr: string) {
    return formatLogDate(dateStr);
  }
  function formatRelativeTime(dateStr: string) {
    return formatRelativeLogTime(dateStr);
  }
  function formatAbsoluteTime(dateStr: string) {
    return formatAbsoluteLogTime(dateStr);
  }
  function getStatusVariant(status: number | string) {
    return getLogStatusVariant(status);
  }
  function getMethodVariant(method: string) {
    return getLogMethodVariant(method);
  }
  function formatDuration(duration: number) {
    return formatLogDuration(duration);
  }
  function getDurationClass(duration: number) {
    return getLogDurationClass(duration);
  }

  async function deleteLogs(): Promise<void> {
    isDeleting.value = true;
    try {
      const olderThanDays = deleteMode.value === 'all' ? 0 : parseInt(deleteMode.value, 10);
      const response = await deleteLogsApi({ older_than_days: olderThanDays });

      const deletedCount = response.deleted_count || 0;
      const message =
        deleteMode.value === 'all'
          ? `Successfully deleted ${deletedCount.toLocaleString()} log entries`
          : `Successfully deleted ${deletedCount.toLocaleString()} log entries older than ${deleteMode.value} days`;

      makeToast(message, 'Logs Deleted', 'success');
      // Closing the modal triggers its @hidden reset (confirm text + mode)
      showDeleteModal.value = false;
      currentItemID.value = 0;
      loadData();
    } catch (error) {
      const errorMsg = extractApiErrorMessage(error, 'Failed to delete logs');
      makeToast(`Failed to delete logs: ${errorMsg}`, 'Error', 'danger');
    } finally {
      isDeleting.value = false;
    }
  }

  onMounted(() => {
    void loadUserList();
  });

  return {
    // composable passthroughs (spread for template/vm access parity)
    ...colorAndSymbols,
    ...text,
    ...table,
    // local state
    user_options,
    method_options,
    status_options,
    mobileSortOptions,
    showLogDetail,
    selectedLog,
    selectedLogIndex,
    fields,
    fields_details,
    showDeleteModal,
    deleteMode,
    isDeleting,
    showExportModal,
    // computed
    mobileSortValue,
    canNavigatePrev,
    canNavigateNext,
    hasActiveFilters,
    activeFilters,
    removeFiltersButtonVariant,
    removeFiltersButtonTitle,
    // methods
    handleRowClick,
    navigateToPreviousLog,
    navigateToNextLog,
    loadUserList,
    requestExcel,
    doExportExcel,
    truncate,
    formatDate,
    formatRelativeTime,
    formatAbsoluteTime,
    getStatusVariant,
    getMethodVariant,
    formatDuration,
    getDurationClass,
    deleteLogs,
  };
}
