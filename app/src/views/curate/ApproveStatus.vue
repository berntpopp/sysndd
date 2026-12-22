<!-- views/curate/ApproveStatus.vue -->
<!--
  ApproveStatus.vue (Phase E.E6 — `converge-approve-status`, exit #13).

  Thin wrapper: delegates all presentation to `ApprovalTableView.vue` and
  keeps only the HTTP layer + the exposed surface the C3 spec drives via
  `wrapper.vm.<member>` (`items_StatusTable`, `totalRows`, `approveModal`,
  `status_info`, `infoApproveStatus`, `handleStatusOk`).
-->
<template>
  <AuthenticatedPageShell
    title="Approve Statuses"
    description="Pending status changes. Approve a status to publish it, edit it first, or dismiss it."
    content-class="authenticated-route-content"
    full-width
  >
    <div class="container-fluid">
      <BContainer fluid>
        <BRow class="justify-content-md-center py-2">
          <BCol col md="12">
            <ApprovalTableView
              ref="tableView"
              :items="items_StatusTable"
              :loading="loading_status_approve"
              :busy="isBusy"
              :approve-title="approveModal.title"
              :dismiss-title="dismissModal.title"
              :approve-has-duplicates="approveModal.hasDuplicates"
              :loading-edit="statusSession.loading.value"
              :edit-load-failed="statusSession.failed.value"
              :saving-edit="statusSession.saving.value"
              :edit-draft="statusDraft"
              :confirming="confirming"
              :status-info="status_info"
              :entity-info="entity_info"
              :status-options="status_options"
              :approve-all-selected="approve_all_selected"
              :user-icon="user_icon"
              :user-style="user_style"
              :stoplights-style="stoplights_style"
              @approve-status="infoApproveStatus($event, 0, null)"
              @dismiss-status="infoDismissStatus($event, 0, null)"
              @edit-status="infoStatus($event, 0, null)"
              @approve-all="checkAllApprove"
              @approve-ok="handleStatusOk(null)"
              @dismiss-ok="handleDismissOk(null)"
              @edit-ok="submitStatusChange"
              @edit-hide="onStatusModalHide"
              @approve-all-ok="handleAllStatusOk"
              @refresh="loadStatusTableData"
              @items-synced="
                (rows) => {
                  totalRows = rows.length;
                }
              "
              @update:status-info="status_info = $event"
              @update:approve-all-selected="approve_all_selected = $event"
            />
          </BCol>
        </BRow>
        <AriaLiveRegion :message="a11yMessage" :politeness="a11yPoliteness" />
        <ConfirmDiscardDialog
          ref="confirmDiscardDialog"
          modal-id="approve-status-confirm-discard"
          @discard="onConfirmDiscard"
          @keep-editing="onKeepEditing"
        />
      </BContainer>
    </div>
  </AuthenticatedPageShell>
</template>
<script setup lang="ts">
import AuthenticatedPageShell from '@/components/layout/AuthenticatedPageShell.vue';
import { onMounted, reactive, ref, getCurrentInstance } from 'vue';
import type { AxiosInstance } from 'axios';
import { apiClient } from '@/api/client';
import { useToast, useColorAndSymbols, useAriaLive } from '@/composables';
import { useUiStore } from '@/stores/ui';
import AriaLiveRegion from '@/components/accessibility/AriaLiveRegion.vue';
import ConfirmDiscardDialog from '@/components/ui/ConfirmDiscardDialog.vue';
import ApprovalTableView from '@/components/ApprovalTableView.vue';
import type { ModalHideEvent } from '@/utils/modalEvents';
import { createFormLoadOwner } from './composables/formLoadOwnership';
import { useApprovalConfirm } from './composables/useApprovalConfirm';
import { useApprovalStatusEditor } from './composables/useApprovalStatusEditor';
import { useEditorDiscardGuard } from './composables/useEditorDiscardGuard';
import { useEntityHeader } from './composables/useEntityHeader';

const { makeToast } = useToast();
const { stoplights_style, user_style, user_icon } = useColorAndSymbols();
const { message: a11yMessage, politeness: a11yPoliteness, announce } = useAriaLive();
const uiStore = useUiStore();
const instance = getCurrentInstance();
// `this.axios` (Vue Test Utils mocks) wins over the production fallback so
// the C3 spec's mocked-axios pattern keeps working. Production fallback is
// `apiClient.raw` — same singleton, same 401 + Bearer interceptors.
const ax = (): AxiosInstance =>
  (instance?.proxy as unknown as { axios?: AxiosInstance } | undefined)?.axios ??
  (apiClient.raw as unknown as AxiosInstance);
const apiBase = (): string => import.meta.env.VITE_API_URL || '';
// v11.0 closeout F2a: the inline Bearer-header construction on every
// authed PUT has been removed. The `apiClient` request interceptor
// (`@/api/client`) reads `useAuth().token.value` and injects the
// Authorization header on every outbound call against the shared axios
// singleton; every `ax()` call here routes through that same singleton
// (either via the `this.axios` test proxy or `axios` itself). See
// `.planning/_archive/legacy-plans/v11.0/closeout.md` §3 F2a.
const items_StatusTable = ref<Array<Record<string, unknown>>>([]);
const totalRows = ref(0);
const isBusy = ref(true);
const loading_status_approve = ref(true);
const approve_all_selected = ref(false);
const status_options = ref<Array<{ id: number | string; label: string }>>([]);
const approveModal = reactive({
  id: 'approve-modal',
  title: '',
  hasDuplicates: false,
  statusId: null as number | null,
  entityId: null as number | null,
});
const dismissModal = reactive({ id: 'dismiss-modal', title: '', statusId: null as number | null });
const statusModal = reactive({ id: 'status-modal', title: '' });
const tableView = ref<{
  showModal: (id: string) => void;
  hideModal: (id: string) => void;
} | null>(null);
const showModal = (id: string) => tableView.value?.showModal(id);
const hideModal = (id: string) => tableView.value?.hideModal(id);

const toast = makeToast as unknown as (
  m: unknown,
  title?: string,
  variant?: string,
  autoHide?: boolean
) => void;
const { entity_info, ...header } = useEntityHeader(ax, (e) => toast(e, 'Error', 'danger'));
const {
  status_info,
  hasStatusChanges,
  statusSession,
  statusDraft,
  loadStatusInfo,
  submitStatusChange,
  ...editor
} = useApprovalStatusEditor({
  getAxios: ax,
  makeToast: toast,
  announce,
  hide: () => hideModal(statusModal.id),
  onSaved: () => loadStatusTableData(),
});
const { confirming, confirm, confirmAll } = useApprovalConfirm({
  makeToast: toast,
  announce,
  hideModal,
  reload: () => loadStatusTableData(),
});
function closeStatus(): void {
  editor.closeStatus();
  header.reset();
}
const { confirmDiscardDialog, onEditorHide, onConfirmDiscard, onKeepEditing } =
  useEditorDiscardGuard({
    status: {
      isDirty: hasStatusChanges,
      close: closeStatus,
      hide: () => hideModal(statusModal.id),
    },
  });
const onStatusModalHide = (event: ModalHideEvent) => onEditorHide('status', event);
async function loadStatusList(): Promise<void> {
  try {
    const r = await ax().get(`${apiBase()}/api/list/status?tree=true`);
    status_options.value = r.data;
    loadStatusTableData();
  } catch (e) {
    makeToast(e, 'Error', 'danger');
  }
}
const queueRequest = createFormLoadOwner();
async function loadStatusTableData(): Promise<void> {
  const request = queueRequest.begin();
  isBusy.value = true;
  try {
    const r = await ax().get(`${apiBase()}/api/status`);
    if (!request.isCurrent()) return;
    items_StatusTable.value = r.data;
    totalRows.value = r.data.length;
  } catch (e) {
    if (request.isCurrent()) makeToast(e, 'Error', 'danger');
  } finally {
    if (request.isCurrent()) {
      uiStore.requestScrollbarUpdate();
      isBusy.value = false;
      loading_status_approve.value = false;
      queueRequest.finish(request);
    }
  }
}
function removeRows(isDecided: (row: Record<string, unknown>) => boolean): void {
  items_StatusTable.value = items_StatusTable.value.filter((row) => !isDecided(row));
  totalRows.value = items_StatusTable.value.length;
}
const removeRow = (statusId: number) => removeRows((row) => row.status_id === statusId);
// Modal openers. Each one captures its row; the answer never depends on another
// request or on what the table shows by then.
function infoApproveStatus(item: Record<string, unknown>, _i: number, _b: unknown): void {
  approveModal.title = `sysndd:${item.entity_id}`;
  approveModal.hasDuplicates = item.duplicate === 'yes';
  approveModal.statusId = (item.status_id as number) ?? null;
  approveModal.entityId = (item.entity_id as number) ?? null;
  showModal(approveModal.id);
}
function infoDismissStatus(item: Record<string, unknown>, _i: number, _b: unknown): void {
  dismissModal.title = `sysndd:${item.entity_id}`;
  dismissModal.statusId = (item.status_id as number) ?? null;
  showModal(dismissModal.id);
}
function infoStatus(item: Record<string, unknown>, _i: number, _b: unknown): void {
  statusModal.title = `sysndd:${item.entity_id}`;
  header.load(item.entity_id as number);
  loadStatusInfo(item.status_id as number);
  showModal(statusModal.id);
}
const decide = (statusId: number, ok: boolean) =>
  ax().put(`${apiBase()}/api/status/approve/${statusId}?status_ok=${ok}`, {});

async function handleStatusOk(_evt: unknown): Promise<void> {
  const { statusId, entityId } = approveModal;
  if (statusId === null) return;
  await confirm(approveModal.id, () => decide(statusId, true), {
    success: 'Status approved successfully',
    failure: 'Error approving status',
    // Approving a status decides every pending status of its entity.
    removeDecided: () => removeRows((row) => row.entity_id === entityId),
    removeRefused: () => removeRow(statusId),
  });
}
async function handleDismissOk(_evt: unknown): Promise<void> {
  const statusId = dismissModal.statusId;
  if (statusId === null) return;
  await confirm(dismissModal.id, () => decide(statusId, false), {
    success: 'Status dismissed successfully',
    failure: 'Error dismissing status',
    removeDecided: () => removeRow(statusId),
    removeRefused: () => removeRow(statusId),
  });
}
async function handleAllStatusOk(): Promise<void> {
  if (!approve_all_selected.value) return;
  await confirmAll(
    'approveAllModal',
    () => ax().put(`${apiBase()}/api/status/approve/all?status_ok=true`, {}),
    {
      fallback: 'All pending statuses were approved.',
      failure: 'Error approving statuses',
      removeDecided: () => removeRows(() => true),
    }
  );
}
function checkAllApprove(): void {
  approve_all_selected.value = false;
  showModal('approveAllModal');
}
onMounted(() => {
  loadStatusList();
});
defineExpose({
  items_StatusTable,
  totalRows,
  approveModal,
  dismissModal,
  statusModal,
  status_info,
  entity_info,
  status_options,
  approve_all_selected,
  infoApproveStatus,
  infoDismissStatus,
  infoStatus,
  handleStatusOk,
  handleDismissOk,
  submitStatusChange,
  handleAllStatusOk,
  checkAllApprove,
  loadStatusTableData,
  loadStatusInfo,
});
</script>
