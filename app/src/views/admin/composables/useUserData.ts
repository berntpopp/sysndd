import { computed, getCurrentInstance, nextTick, onBeforeUnmount, ref } from 'vue';

import { getUserTable, getRoleList, listUsersByRole } from '@/api/user';
import type { UserTableResponse } from '@/api/user';
import { useCursorTableState } from '@/composables/useCursorTableState';
import { useExcelExport } from '@/composables/useExcelExport';
import { useFilterPresets } from '@/composables/useFilterPresets';
import { warnAboutCutExport } from '@/utils/exportLimit';

// Module-level TRANSPORT dedup + 500ms response cache (preserves the existing
// cross-instance semantics from ManageUser.vue line 760). The cached response is
// keyed by its own params (`moduleLastApiResponseParams`) so it is never served
// for a request whose params differ (#535 S5b). Consumer-state ownership is
// instance-local (see `instanceGeneration`), so one instance cannot suppress
// another's response or leave its `isBusy` stuck.
let moduleLastApiCallTime = 0;
let moduleLastApiResponse: unknown = null;
let moduleLastApiResponseParams: string | null = null;
// A transport slot belongs to its exact parameter key. The old boolean dedup
// silently returned for a second live instance, leaving that instance with no
// rows; callers now subscribe to this promise and apply only if their own
// instance intent is still current (#535 S5c).
const moduleInFlightByParams = new Map<string, Promise<UserTableResponse>>();
let moduleTransportEpoch = 0;

/** Reset the module-level cache — for use in tests only. */
export function __resetUserDataCache(): void {
  moduleLastApiCallTime = 0;
  moduleLastApiResponse = null;
  moduleLastApiResponseParams = null;
  moduleTransportEpoch += 1;
  moduleInFlightByParams.clear();
}

export interface FilterEntry {
  content: string | null;
  join_char: string | null;
  operator: string;
}

export type ManageUserFilter = Record<string, FilterEntry>;

export function createEmptyUserFilter(): ManageUserFilter {
  return {
    any: { content: null, join_char: null, operator: 'contains' },
    user_name: { content: null, join_char: null, operator: 'contains' },
    email: { content: null, join_char: null, operator: 'contains' },
    user_role: { content: null, join_char: ',', operator: 'any' },
    approved: { content: null, join_char: null, operator: 'equals' },
    abbreviation: { content: null, join_char: null, operator: 'contains' },
    first_name: { content: null, join_char: null, operator: 'contains' },
    family_name: { content: null, join_char: null, operator: 'contains' },
    orcid: { content: null, join_char: null, operator: 'contains' },
    comment: { content: null, join_char: null, operator: 'contains' },
  };
}

export interface RoleOption {
  value: string;
  text: string;
}

export interface UserOption {
  value: number;
  text: string;
  role: string;
}

export interface UseUserDataOptions {
  onToast?: (...args: unknown[]) => void;
  onScrollbarUpdate?: () => void;
}

export function useUserData(options: UseUserDataOptions = {}) {
  const { onToast, onScrollbarUpdate } = options;

  const tableData = useCursorTableState<ManageUserFilter>({
    inputs: { pageSizeInput: 25, sortInput: '+user_name' },
    createFilter: createEmptyUserFilter,
    defaultSort: { key: 'user_name', order: 'asc' },
    load: loadData,
    makeToast: (...args) => onToast?.(...args),
  });
  const { filter, filtered, isInitializing, updateBrowserUrl } = tableData;
  const filterPresets = useFilterPresets('sysndd-manage-user-presets');
  const { isExporting: isWritingExcel, exportToExcel } = useExcelExport();
  const isFetchingExport = ref(false);
  const isExporting = computed(() => isFetchingExport.value || isWritingExcel.value);

  const users = ref<Array<Record<string, unknown>>>([]);
  const role_options = ref<RoleOption[]>([]);
  const user_options = ref<UserOption[]>([]);
  let loadDataDebounceTimer: ReturnType<typeof setTimeout> | null = null;

  // Instance-local request ownership (#535 S5b/S5c). Two orthogonal signals:
  //  - `latestIntent` is the params string of the most recent load intent, set the
  //    moment a load is requested (loadData schedule / loadDataNow). An in-flight
  //    response applies only if its params still equal `latestIntent`, which closes
  //    the 50ms debounce window (refs already describe P2 while P1 is in flight)
  //    WITHOUT orphaning a deduped identical request (same params → same intent).
  //  - `intentGeneration` is bumped the instant this instance records a load
  //    intent, including a shared in-flight subscription. `disposed` stops any
  //    late continuation from mutating a torn-down instance.
  let intentGeneration = 0;
  let latestIntent: string | null = null;
  let disposed = false;
  // Independent per-loader generations for the static option lists (#535 S5b MEDIUM):
  // an older loadRoleList()/loadUserList() completing last must not overwrite the
  // newer snapshot.
  let roleListGeneration = 0;
  let userListGeneration = 0;

  function buildUrlParam(): string {
    return `sort=${tableData.sort.value}&filter=${tableData.filter_string.value}&page_after=${tableData.currentItemID.value}&page_size=${tableData.perPage.value}`;
  }

  function applyApiResponse(data: UserTableResponse, stillOwner: () => boolean): void {
    // meta is typed `unknown` on the envelope; it's a 1-element array of paging
    // scalars (Plumber may serialize numbers as strings, hence Number()).
    const meta = ((data.meta as Array<Record<string, unknown>>) ?? [])[0] ?? {};
    users.value = data.data as unknown as Array<Record<string, unknown>>;
    // The page number is written a tick later, so it re-checks ownership: a newer
    // request or an unmount may have superseded this response by then.
    tableData.applyMeta(meta, stillOwner);
    onScrollbarUpdate?.();
  }

  function beginLoadIntent(): { generation: number; params: string } {
    const params = buildUrlParam();
    latestIntent = params;
    return { generation: ++intentGeneration, params };
  }

  async function applyCurrentResponse(
    data: UserTableResponse,
    urlParam: string,
    stillOwner: () => boolean
  ): Promise<void> {
    if (!stillOwner()) return;
    applyApiResponse(data, stillOwner);
    if (stillOwner()) updateBrowserUrl();
    if (stillOwner() && urlParam === latestIntent) tableData.isBusy.value = false;
  }

  async function doLoadData({
    generation,
    params: urlParam,
  }: {
    generation: number;
    params: string;
  }): Promise<void> {
    const now = Date.now();
    const stillOwner = (): boolean =>
      !disposed && generation === intentGeneration && urlParam === latestIntent;

    if (stillOwner()) tableData.isBusy.value = true;

    // Recent-response cache: serve only a NON-NULL response stored under THESE
    // params, and only if this instance still wants them.
    if (
      moduleLastApiResponseParams === urlParam &&
      moduleLastApiResponse != null &&
      now - moduleLastApiCallTime < 500
    ) {
      if (stillOwner()) {
        // A current cache hit is a completed current intent: apply, sync the URL,
        // and clear busy — otherwise a still-pending superseded request (A→B→cached-A)
        // could leave isBusy stuck true forever.
        await applyCurrentResponse(
          moduleLastApiResponse as UserTableResponse,
          urlParam,
          stillOwner
        );
      }
      return;
    }

    const sharedPromise = moduleInFlightByParams.get(urlParam);
    if (sharedPromise) {
      try {
        await applyCurrentResponse(await sharedPromise, urlParam, stillOwner);
      } catch (e) {
        if (stillOwner()) await handleLoadError(e);
      } finally {
        if (stillOwner()) tableData.isBusy.value = false;
      }
      return;
    }

    const transportEpoch = moduleTransportEpoch;
    const promise = getUserTable({
      sort: tableData.sort.value,
      filter: tableData.filter_string.value,
      page_after: tableData.currentItemID.value,
      page_size: String(tableData.perPage.value),
    });
    moduleInFlightByParams.set(urlParam, promise);
    moduleLastApiCallTime = now;
    moduleLastApiResponse = null;
    moduleLastApiResponseParams = null;
    const ownsSlot = (): boolean =>
      moduleTransportEpoch === transportEpoch && moduleInFlightByParams.get(urlParam) === promise;

    try {
      const data = await promise;
      if (ownsSlot()) {
        moduleInFlightByParams.delete(urlParam);
        moduleLastApiResponse = data;
        moduleLastApiResponseParams = urlParam;
      }
      await applyCurrentResponse(data, urlParam, stillOwner);
    } catch (e) {
      if (ownsSlot()) moduleInFlightByParams.delete(urlParam);
      if (stillOwner()) await handleLoadError(e);
    } finally {
      if (stillOwner()) tableData.isBusy.value = false;
    }
  }

  async function handleLoadError(error: unknown): Promise<void> {
    if (tableData.dropRejectedCursor(error)) await loadDataNow();
    else onToast?.(error, 'Error', 'danger');
  }

  function loadData(): void {
    // Record the new intent immediately (before the debounce) so an in-flight
    // response for the previous intent is superseded even during the 50ms window.
    const intent = beginLoadIntent();
    if (loadDataDebounceTimer) clearTimeout(loadDataDebounceTimer);
    loadDataDebounceTimer = setTimeout(() => {
      loadDataDebounceTimer = null;
      void doLoadData(intent);
    }, 50);
  }

  // Bypasses debounce for tests + first-paint
  async function loadDataNow(): Promise<void> {
    const intent = beginLoadIntent();
    if (loadDataDebounceTimer) {
      clearTimeout(loadDataDebounceTimer);
      loadDataDebounceTimer = null;
    }
    return doLoadData(intent);
  }

  async function loadRoleList(): Promise<void> {
    const myGen = ++roleListGeneration;
    const stillCurrent = (): boolean => !disposed && myGen === roleListGeneration;
    try {
      const roles = await getRoleList();
      if (!stillCurrent()) return; // superseded by a newer load or a torn-down instance
      role_options.value = roles.map((item) => ({
        value: item.role,
        text: item.role,
      }));
    } catch (e) {
      if (!stillCurrent()) return;
      onToast?.(e, 'Error', 'danger');
    }
  }

  async function loadUserList(): Promise<void> {
    const myGen = ++userListGeneration;
    const stillCurrent = (): boolean => !disposed && myGen === userListGeneration;
    try {
      const list = await listUsersByRole({ roles: 'Curator,Reviewer' });
      if (!stillCurrent()) return; // superseded by a newer load or a torn-down instance
      user_options.value = list.map((item) => ({
        value: item.user_id,
        text: item.user_name,
        role: item.user_role,
      }));
    } catch (e) {
      if (!stillCurrent()) return;
      onToast?.(e, 'Error', 'danger');
    }
  }

  /** Excel export of all users that match the current filter. */
  async function handleExport(): Promise<void> {
    isFetchingExport.value = true;
    const matchingRows = tableData.totalRows.value;
    try {
      const { data } = await getUserTable({
        sort: tableData.sort.value,
        filter: tableData.filter_string.value,
        page_after: 0,
        page_size: 'all',
      });
      await exportToExcel(data as unknown as Array<Record<string, unknown>>, {
        filename: `users_export_${new Date().toISOString().split('T')[0]}`,
        sheetName: 'Users',
        headers: {
          user_name: 'User Name',
          email: 'Email',
          user_role: 'Role',
          approved: 'Approved',
          abbreviation: 'Abbreviation',
          first_name: 'First Name',
          family_name: 'Family Name',
          orcid: 'ORCID',
          comment: 'Comment',
          created_at: 'Created',
        },
      });
      warnAboutCutExport(matchingRows, (...args) => onToast?.(...args));
    } catch (e) {
      onToast?.(e, 'Export failed', 'danger');
    } finally {
      isFetchingExport.value = false;
    }
  }

  function loadFilterPreset(name: string): boolean {
    const preset = filterPresets.loadPreset(name);
    if (!preset) return false;
    Object.keys(preset).forEach((key) => {
      if (filter.value[key]) filter.value[key] = preset[key] as FilterEntry;
    });
    filtered();
    return true;
  }

  function deleteFilterPreset(name: string): void {
    filterPresets.deletePreset(name);
  }

  function saveFilterPreset(name: string): void {
    filterPresets.savePreset(name, JSON.parse(JSON.stringify(filter.value)));
  }

  // Filter-preset naming uses the app's modal language (SavePresetModal) rather
  // than a native window.prompt(); the modal state lives here next to the
  // preset actions it drives.
  const savePresetModalOpen = ref(false);

  function confirmSavePreset(name: string): void {
    saveFilterPreset(name);
    onToast?.(`Saved preset: ${name}`, 'Filter Preset', 'success', true, 3000);
  }

  function setInitialized(): void {
    nextTick(() => {
      isInitializing.value = false;
    });
  }

  // Teardown: cancel a pending debounce and invalidate ownership so a late
  // response cannot apply rows or call history.replaceState() after the view has
  // unmounted/navigated away. Guarded so a bare composable call (unit tests) does
  // not warn about a lifecycle hook registered outside a component setup.
  function dispose(): void {
    disposed = true;
    if (loadDataDebounceTimer) {
      clearTimeout(loadDataDebounceTimer);
      loadDataDebounceTimer = null;
    }
  }
  if (getCurrentInstance()) {
    onBeforeUnmount(dispose);
  }

  return {
    // table state and handlers passthrough
    ...tableData,
    // the header reports the whole sort array (`update:sort-by`)
    handleSortUpdate: tableData.handleSortByUpdate,
    isExporting,
    exportToExcel,
    filterPresets,
    // owned state
    users,
    role_options,
    roleOptions: role_options, // canonical TS name
    user_options,
    // actions
    loadData,
    loadDataNow,
    loadRoleList,
    loadUserList,
    handleExport,
    loadFilterPreset,
    deleteFilterPreset,
    saveFilterPreset,
    savePresetModalOpen,
    confirmSavePreset,
    setInitialized,
    // Teardown hook (auto-invoked on unmount when mounted; exposed for tests).
    dispose,
  };
}
