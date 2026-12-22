// views/curate/composables/useApproveReviewController.ts
/**
 * Controller composable for `ApproveReview.vue` (Wave 2 Task 8, #346).
 *
 * Owns the queue data and the modal orchestration; the view stays a thin shell
 * wiring these return values into the template. The two editors
 * (`useApprovalReviewEditor`, `useApprovalStatusEditor`), the confirmation
 * dialogs (`useApprovalConfirm`) and the unsaved-changes question
 * (`useEditorDiscardGuard`) are separate composables, the last three shared
 * with ApproveStatus. Every name returned here is re-exported by the view's
 * `defineExpose` under the exact same name (see `ApproveReview.spec.ts`).
 *
 * `useReviewApprovalActions` (HTTP plumbing) and `useReviewHelpers` (pure
 * PMID/tree/table helpers) stay untouched, separate composables. The
 * synopsis/comment/category/problematic dirty-state comparisons live in
 * `../utils/reviewApprovalSnapshots` so they are unit-testable standalone.
 */

import { getCurrentInstance, onMounted, reactive, ref, watch } from 'vue';
import type { AxiosInstance } from 'axios';
import { apiClient } from '@/api/client';
import { useToast, useColorAndSymbols, useText, useAriaLive } from '@/composables';
import { useUiStore } from '@/stores/ui';

import useApprovalTableData from '@/composables/review/useApprovalTableData';
import {
  approveReview,
  dismissReview,
  approveStatus,
  approveAllReviews,
} from '@/composables/review/useReviewApprovalActions';
import {
  sanitizePMID as sanitizeInput,
  tagValidatorPMID,
  reviewTableFields,
  reviewLegendItems,
} from '@/composables/review/useReviewHelpers';
import { extractApiErrorMessage, isOutdatedRecordError } from '@/utils/api-errors';
import type { ModalHideEvent } from '@/utils/modalEvents';
import { transformModifierTree, type ModifierTreeNode } from '@/utils/modifierTree';
import { createFormLoadOwner } from './formLoadOwnership';
import { useApprovalConfirm } from './useApprovalConfirm';
import { useApprovalReviewEditor } from './useApprovalReviewEditor';
import { useApprovalStatusEditor } from './useApprovalStatusEditor';
import { useEditorDiscardGuard } from './useEditorDiscardGuard';
import { useEntityHeader } from './useEntityHeader';

export function useApproveReviewController() {
  const { makeToast } = useToast();
  const { stoplights_style, user_style, user_icon } = useColorAndSymbols();
  useText();
  const { message: a11yMessage, politeness: a11yPoliteness, announce } = useAriaLive();
  const uiStore = useUiStore();

  // Lazy injected compatibility: resolve the HTTP client and modal $refs via
  // the live component instance so `this.axios` (Vue Test Utils mocks) wins
  // over the production fallback (`apiClient.raw`, same singleton + 401/
  // Authorization interceptors) during unit tests. `getCurrentInstance()` is
  // valid here because this composable is invoked synchronously from the
  // view's own setup — see the C1 functional spec.
  const instance = getCurrentInstance();
  const getAxios = (): AxiosInstance => {
    const injected = (instance?.proxy as unknown as { axios?: AxiosInstance } | undefined)?.axios;
    return injected ?? (apiClient.raw as unknown as AxiosInstance);
  };
  const showModal = (id: string): void => {
    const handle = (instance?.proxy as unknown as { $refs?: Record<string, unknown> } | undefined)
      ?.$refs?.[id] as { show?: () => void } | undefined;
    handle?.show?.();
  };
  const hideModal = (id: string): void => {
    const handle = (instance?.proxy as unknown as { $refs?: Record<string, unknown> } | undefined)
      ?.$refs?.[id] as { hide?: () => void } | undefined;
    handle?.hide?.();
  };

  // Table data
  const {
    items: items_ReviewTable,
    onFiltered,
    totalRows,
    currentPage,
    perPage,
    pageOptions,
    sortBy,
    isBusy,
    filters,
    categoryOptions,
    userOptions,
    filteredItems,
  } = useApprovalTableData({
    initialSortBy: [{ key: 'review_user_name', order: 'asc' }],
    initialPerPage: 100,
  });
  const filterText = ref<string | null>(null);
  watch(filteredItems, (list) => {
    totalRows.value = list.length;
  });

  // Flags
  const loadingReviewApprove = ref(true);

  const legendItems = reviewLegendItems;
  const fieldsReviewTable = reviewTableFields;

  // Modal descriptors (preserve names the C1 spec expects)
  const approveModal = reactive({ id: 'approve-modal', title: '' });
  const reviewModal = reactive({ id: 'review-modal', title: '' });
  const dismissModal = reactive({
    id: 'dismiss-modal',
    title: '',
    reviewId: null as number | null,
  });
  const statusModal = reactive({ id: 'status-modal', title: '' });

  // Domain state
  const phenotypes_options = ref<ModifierTreeNode[]>([]);
  const variation_ontology_options = ref<ModifierTreeNode[]>([]);
  const status_options = ref<Array<{ id: number | string; label: string }>>([]);

  /** The queue row an approve dialog was opened for. */
  const entity = ref<Record<string, unknown>>({});
  const approve_all_selected = ref(false);
  const status_approved = ref(false);

  const toast = makeToast as unknown as (
    m: unknown,
    title?: string,
    variant?: string,
    autoHide?: boolean
  ) => void;
  const header = useEntityHeader(getAxios, (e) => toast(e, 'Error', 'danger'));
  const reviewEditor = useApprovalReviewEditor({
    getAxios,
    makeToast: toast,
    announce,
    hide: () => hideModal(reviewModal.id),
    onSaved: () => loadReviewTableData(),
  });
  const statusEditor = useApprovalStatusEditor({
    getAxios,
    makeToast: toast,
    announce,
    hide: () => hideModal(statusModal.id),
    onSaved: () => loadReviewTableData(),
  });

  // Data loaders (HTTP surface lives in useReviewApprovalActions for E6 reuse)
  async function loadStatusList(): Promise<void> {
    try {
      const r = await getAxios().get(`${import.meta.env.VITE_API_URL}/api/list/status?tree=true`);
      status_options.value = r.data;
    } catch (e) {
      makeToast(e, 'Error', 'danger');
    }
  }
  async function loadPhenotypesList(): Promise<void> {
    try {
      const r = await getAxios().get(
        `${import.meta.env.VITE_API_URL}/api/list/phenotype?tree=true`
      );
      const raw = Array.isArray(r.data) ? r.data : r.data?.data || [];
      phenotypes_options.value = transformModifierTree(raw);
    } catch (e) {
      makeToast(e, 'Error', 'danger');
      phenotypes_options.value = [];
    }
  }
  async function loadVariationOntologyList(): Promise<void> {
    try {
      const r = await getAxios().get(
        `${import.meta.env.VITE_API_URL}/api/list/variation_ontology?tree=true`
      );
      const raw = Array.isArray(r.data) ? r.data : r.data?.data || [];
      variation_ontology_options.value = transformModifierTree(raw);
    } catch (e) {
      makeToast(e, 'Error', 'danger');
      variation_ontology_options.value = [];
    }
  }
  const queueRequest = createFormLoadOwner();
  async function loadReviewTableData(): Promise<void> {
    const request = queueRequest.begin();
    isBusy.value = true;
    try {
      // v11.0 closeout F2a: the inline Authorization header construction
      // here has been removed. The `apiClient` request interceptor
      // (`@/api/client`) reads `useAuth().token.value` and injects the
      // Bearer header on every outbound call against the shared axios
      // singleton. `getAxios()` resolves to either the `this.axios` test
      // proxy or the singleton, both of which flow through the interceptor.
      const r = await getAxios().get(`${import.meta.env.VITE_API_URL}/api/review`);
      if (!request.isCurrent()) return;
      items_ReviewTable.value = r.data;
      totalRows.value = r.data.length;
    } catch (e) {
      if (request.isCurrent()) makeToast(e, 'Error', 'danger');
    } finally {
      if (request.isCurrent()) {
        uiStore.requestScrollbarUpdate();
        isBusy.value = false;
        loadingReviewApprove.value = false;
        queueRequest.finish(request);
      }
    }
  }
  function removeRows(isDecided: (row: Record<string, unknown>) => boolean): void {
    items_ReviewTable.value = items_ReviewTable.value.filter((row) => !isDecided(row));
  }
  const removeRow = (reviewId: number) => removeRows((row) => row.review_id === reviewId);

  // Modal openers. Each one captures its row; nothing is read back from the
  // table when the dialog is answered.
  function infoReview(
    item: Record<string, unknown> & { entity_id?: number; review_id?: number }
  ): void {
    if (item.review_id == null) return;
    reviewModal.title = `sysndd:${item.entity_id}`;
    if (item.entity_id != null) header.load(item.entity_id);
    reviewEditor.loadReviewInfo(item.review_id);
    showModal(reviewModal.id);
  }
  function infoApproveReview(item: Record<string, unknown>): void {
    approveModal.title = `sysndd:${item.entity_id}`;
    entity.value = { ...item };
    resetApproveModal();
    showModal(approveModal.id);
  }
  function infoDismissReview(
    item: Record<string, unknown> & { entity_id?: number; review_id?: number }
  ): void {
    dismissModal.title = `sysndd:${item.entity_id}`;
    dismissModal.reviewId = item.review_id ?? null;
    showModal(dismissModal.id);
  }
  function infoStatus(
    item: Record<string, unknown> & { entity_id?: number; newest_status?: number }
  ): void {
    if (item.newest_status == null) {
      toast('This entity has no status to edit.', 'Error', 'danger');
      return;
    }
    statusModal.title = `sysndd:${item.entity_id}`;
    if (item.entity_id != null) header.load(item.entity_id);
    statusEditor.loadStatusInfo(item.newest_status);
    showModal(statusModal.id);
  }
  function checkAllApprove(): void {
    approve_all_selected.value = false;
    showModal('approveAllModal');
  }

  // Confirmation dialogs
  const { confirming, confirm, confirmAll } = useApprovalConfirm({
    makeToast: toast,
    announce,
    hideModal,
    reload: () => loadReviewTableData(),
  });

  async function handleDismissOk(): Promise<void> {
    const reviewId = dismissModal.reviewId;
    if (reviewId === null) return;
    await confirm(dismissModal.id, () => dismissReview(getAxios(), reviewId), {
      success: 'Review dismissed successfully',
      failure: 'Error dismissing review',
      removeDecided: () => removeRow(reviewId),
      removeRefused: () => removeRow(reviewId),
    });
  }

  /** The review already approved in the open dialog, when only its status failed. */
  let approvedReviewId: number | null = null;

  async function handleApproveOk(): Promise<void> {
    const row = entity.value as {
      review_id?: number;
      entity_id?: number;
      status_change?: number;
      newest_status?: number;
    };
    const reviewId = row.review_id;
    if (reviewId == null) return;
    const withStatus = status_approved.value && Number(row.status_change) === 1;

    // Approving a review decides every pending review of its entity.
    const removeDecided = () => removeRows((item) => item.entity_id === row.entity_id);

    await confirm(
      approveModal.id,
      async () => {
        if (approvedReviewId !== reviewId) {
          await approveReview(getAxios(), reviewId);
          approvedReviewId = reviewId;
          announce('Review approved successfully');
          removeDecided();
        }
        // The status goes live only together with an approved review.
        if (!withStatus) return;
        try {
          await approveStatus(getAxios(), row.newest_status);
        } catch (e) {
          const reason = extractApiErrorMessage(e, 'Unknown error');
          const outcome = `The review was approved, but the status was not: ${reason}`;
          // `confirm` closes the dialog and reloads: there is nothing to retry.
          if (isOutdatedRecordError(e)) throw new Error(outcome, { cause: e });
          void loadReviewTableData();
          throw new Error(`${outcome} Approve again to retry the status.`, { cause: e });
        }
        announce('Status also approved');
      },
      {
        failure: 'Error approving review',
        removeDecided,
        removeRefused: () => removeRow(reviewId),
      }
    );
  }

  async function handleAllReviewsOk(): Promise<void> {
    if (!approve_all_selected.value) return;
    await confirmAll('approveAllModal', () => approveAllReviews(getAxios()), {
      fallback: 'All pending reviews were approved.',
      failure: 'Error approving reviews',
      removeDecided: () => removeRows(() => true),
    });
  }

  // Resets + modal hide confirm
  function closeReview(): void {
    reviewEditor.closeReview();
    header.reset();
  }
  function closeStatus(): void {
    statusEditor.closeStatus();
    header.reset();
  }
  function resetForm(): void {
    closeReview();
    closeStatus();
  }
  function resetApproveModal(): void {
    status_approved.value = false;
    approvedReviewId = null;
  }

  const discardGuard = useEditorDiscardGuard({
    review: {
      isDirty: reviewEditor.hasReviewChanges,
      close: closeReview,
      hide: () => hideModal(reviewModal.id),
    },
    status: {
      isDirty: statusEditor.hasStatusChanges,
      close: closeStatus,
      hide: () => hideModal(statusModal.id),
    },
  });
  const onReviewModalHide = (event: ModalHideEvent) => discardGuard.onEditorHide('review', event);
  const onStatusModalHide = (event: ModalHideEvent) => discardGuard.onEditorHide('status', event);

  onMounted(() => {
    loadStatusList();
    loadPhenotypesList();
    loadVariationOntologyList();
    loadReviewTableData();
  });

  return {
    // color/symbols + a11y passthroughs the template binds directly
    stoplights_style,
    user_style,
    user_icon,
    a11yMessage,
    a11yPoliteness,

    // table data
    items_ReviewTable,
    totalRows,
    currentPage,
    perPage,
    pageOptions,
    sortBy,
    isBusy,
    filters,
    categoryOptions,
    userOptions,
    filteredItems,
    filterText,

    // flags
    loadingReviewApprove,
    confirming,
    reviewSession: reviewEditor.reviewSession,
    statusSession: statusEditor.statusSession,

    // static table config
    legendItems,
    fieldsReviewTable,

    // modal descriptors
    approveModal,
    reviewModal,
    dismissModal,
    statusModal,
    confirmDiscardDialog: discardGuard.confirmDiscardDialog,

    // domain state
    phenotypes_options,
    variation_ontology_options,
    status_options,
    entity,
    entity_info: header.entity_info,
    review_info: reviewEditor.review_info,
    status_info: statusEditor.status_info,
    select_phenotype: reviewEditor.select_phenotype,
    select_variation: reviewEditor.select_variation,
    variationZones: reviewEditor.variationZones, // #612
    select_additional_references: reviewEditor.select_additional_references,
    select_gene_reviews: reviewEditor.select_gene_reviews,
    approve_all_selected,
    status_approved,
    pendingDiscardTarget: discardGuard.pendingDiscardTarget,
    reviewDraft: reviewEditor.reviewDraft,
    statusDraft: statusEditor.statusDraft,
    reviewLoadedData: reviewEditor.reviewLoadedData,
    statusLoadedData: statusEditor.statusLoadedData,
    hasReviewChanges: reviewEditor.hasReviewChanges,
    hasStatusChanges: statusEditor.hasStatusChanges,

    // loaders
    loadReviewTableData,
    loadReviewInfo: reviewEditor.loadReviewInfo,
    loadStatusInfo: statusEditor.loadStatusInfo,

    // submissions
    submitReviewChange: reviewEditor.submitReviewChange,
    submitStatusChange: statusEditor.submitStatusChange,
    handleApproveOk,
    handleDismissOk,
    handleAllReviewsOk,

    // modal openers
    infoReview,
    infoStatus,
    infoApproveReview,
    infoDismissReview,
    checkAllApprove,

    // resets + discard
    resetForm,
    resetApproveModal,
    onReviewModalHide,
    onStatusModalHide,
    onConfirmDiscard: discardGuard.onConfirmDiscard,
    onKeepEditing: discardGuard.onKeepEditing,
    onFiltered,

    // pure helpers re-exposed for the C1 spec contract
    tagValidatorPMID,
    sanitizeInput,
  };
}

export default useApproveReviewController;
