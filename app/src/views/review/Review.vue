<!-- views/review/Review.vue -->
<template>
  <AuthenticatedPageShell
    title="Re-review"
    description="Review assigned entities, update curation status, and submit completed re-review work."
    :meta="`${totalRows} ${totalRows === 1 ? 'entity' : 'entities'}`"
    content-class="review-page"
  >
    <BSpinner v-if="loading" label="Loading..." class="float-center m-5" />
    <template v-else>
      <ReviewQueueTable
        :filtered-items="filteredItems"
        :fields="fields"
        :is-busy="isBusy"
        :total-rows="totalRows"
        :legend-items="legendItems"
        :user="user"
        :curator-mode="curator_mode"
        :empty-text="empty_table_text[curation_selected]"
        :filter="filter"
        :filter-on="filterOn"
        :category-filter="categoryFilter"
        :user-filter="userFilter"
        :sort-by="sortBy"
        :category-filter-options="categoryFilterOptions"
        :user-filter-options="userFilterOptions"
        :active-quick-filters="activeQuickFilters"
        :available-quick-filters="availableQuickFilters"
        :current-page="currentPage"
        :per-page="perPage"
        :page-options="pageOptions"
        :curation-selected="curation_selected"
        :user-icon="user_icon"
        :user-style="user_style"
        :ndd-icon-text="ndd_icon_text"
        :data-age-text="data_age_text"
        :data-age-style="data_age_style"
        :date-year-age="dateYearAge"
        @refresh="loadReReviewData"
        @new-batch="newBatchApplication"
        @add-quick-filter="addQuickFilter"
        @remove-quick-filter="removeQuickFilter"
        @info-review="infoReview"
        @info-status="infoStatus"
        @info-submit="infoSubmit"
        @info-approve="infoApprove"
        @info-refuse="infoRefuse"
        @filtered="onFiltered"
        @update:filter="filter = $event"
        @update:category-filter="categoryFilter = $event"
        @update:user-filter="userFilter = $event"
        @update:sort-by="handleSortByUpdate"
        @update:current-page="currentPage = $event"
        @update:per-page="perPage = $event"
        @update:curation-selected="curation_selected = $event"
      />

      <!--
        W6 of v11.1 finish-hardening — modals are extracted into focused
        presentational components under `./components/`. Each component
        owns its template + slot bindings only; data, mutations, and the
        BModal `$ref` show/hide handshake stay in the parent so the
        existing test surface against this view keeps working.
      -->
      <ReviewEditModal
        ref="reviewModalRef"
        :modal-descriptor="reviewModal"
        :form-data="reviewFormData"
        :review-info="review_info"
        :entity-info="entity_info"
        :phenotypes-options="phenotypes_options"
        :variation-options="variation_ontology_options"
        :loading="reviewFormLoading"
        :is-saving="reviewSaving"
        :dirty="reviewFormHasChanges"
        :user-icon="user_icon"
        :variation-zones="reviewVariationZones"
        @show="onReviewModalShow"
        @ok="submitReviewChange"
      />

      <StatusEditModal
        ref="statusModalRef"
        :modal-descriptor="statusModal"
        :form-data="statusFormData"
        :entity-info="entity_info"
        :status-options="status_options"
        :loading="statusFormLoading"
        :is-saving="statusSaving"
        :dirty="statusFormHasChanges"
        :user-icon="user_icon"
        @show="onStatusModalShow"
        @ok="submitStatusChange"
      />

      <SubmitConfirmModal
        ref="submitModalRef"
        :modal-descriptor="submitModal"
        :busy="reReviewMutating"
        @ok="handleSubmitOk"
      />

      <RefuseConfirmModal
        ref="refuseModalRef"
        :modal-descriptor="refuseModal"
        :busy="reReviewMutating"
        :reason="refuse_reason"
        @ok="handleRefuseOk"
        @update:reason="refuse_reason = $event"
      />

      <ApproveDecisionModal
        ref="approveModalRef"
        :modal-descriptor="approveModal"
        :busy="reReviewMutating"
        :review-approved="review_approved"
        :status-approved="status_approved"
        @ok="handleApproveOk"
        @unsubmit="handleUnsetSubmission"
        @update:review-approved="review_approved = $event"
        @update:status-approved="status_approved = $event"
      />

      <!-- AriaLiveRegion for screen reader announcements -->
      <AriaLiveRegion :message="a11yMessage" :politeness="a11yPoliteness" />
    </template>
  </AuthenticatedPageShell>
</template>

<script>
import { computed, ref, watch } from 'vue';
import { useToast, useColorAndSymbols, useText, useAriaLive } from '@/composables';
import { useAuth } from '@/composables/useAuth';
import useStatusForm from '@/views/curate/composables/useStatusForm';
import useReviewForm from '@/views/curate/composables/useReviewForm';
import useEditSession from '@/views/curate/composables/useEditSession';
import useReviewData from './composables/useReviewData';
import useReviewFilters from './composables/useReviewFilters';
import useReviewModals from './composables/useReviewModals';
import useReviewActions from './composables/useReviewActions';
import AriaLiveRegion from '@/components/accessibility/AriaLiveRegion.vue';
import AuthenticatedPageShell from '@/components/layout/AuthenticatedPageShell.vue';

// W6 presentational components.
import ReviewQueueTable from './components/ReviewQueueTable.vue';
import ReviewEditModal from './components/ReviewEditModal.vue';
import StatusEditModal from './components/StatusEditModal.vue';
import SubmitConfirmModal from './components/SubmitConfirmModal.vue';
import RefuseConfirmModal from './components/RefuseConfirmModal.vue';
import ApproveDecisionModal from './components/ApproveDecisionModal.vue';

// Import the utilities file
import Utils from '@/assets/js/utils';
import { TABLE_FIELDS, LEGEND_ITEMS, EMPTY_USER } from './reviewTableConfig';

// W6 of v11.1 finish-hardening — orchestration shell.
//
// Every data-loading, filter, modal, and mutation concern lives in a
// dedicated composable under `./composables/`. This file's `setup()`
// instantiates the four composables, wires them together, and exposes
// their public APIs to the Options-API template via the spread return.
// Methods retained on the component are either thin glue (e.g. modal
// `$refs.show()`, `loadReReviewData` orchestration that calls into both
// the data composable AND the filter pagination reset) or pure
// formatting helpers (`truncate`, `dateYearAge`).

export default {
  name: 'ReviewView',
  components: {
    AuthenticatedPageShell,
    AriaLiveRegion,
    ReviewQueueTable,
    ReviewEditModal,
    StatusEditModal,
    SubmitConfirmModal,
    RefuseConfirmModal,
    ApproveDecisionModal,
  },
  setup() {
    const { makeToast } = useToast();
    const colorAndSymbols = useColorAndSymbols();
    const text = useText();
    const { message: a11yMessage, politeness: a11yPoliteness, announce } = useAriaLive();

    const onComposableError = (e) => {
      makeToast(e, 'Error', 'danger');
    };

    // W6 composables: data + filters + modals + actions.
    const data = useReviewData({ onError: onComposableError });
    const filters = useReviewFilters(data.items);
    const modals = useReviewModals();
    const actions = useReviewActions({ onError: onComposableError });

    // Pre-existing curate-form composables (re-used unchanged).
    const statusForm = useStatusForm();
    const {
      formData: statusFormData,
      loading: statusFormLoading,
      hasChanges: statusFormHasChanges,
    } = statusForm;
    const reviewForm = useReviewForm();
    const {
      formData: reviewFormData,
      loading: reviewFormLoading,
      hasChanges: reviewFormHasChanges,
      // #608: the three-zone variation-ontology provenance state. Destructured
      // to a top-level setup key because a nested object's refs are not
      // unwrapped in an Options-API template.
      variationZones: reviewVariationZones,
    } = reviewForm;

    // One open-edit-save cycle per editor: which queue row is being edited, and
    // whether it may be saved.
    const reviewEdit = useEditSession();
    const statusEdit = useEditSession();

    // Pagination + curator-mode local state. These are not owned by any
    // composable: pagination is BTable-specific and the curator-mode flag
    // is hydrated from `useAuth()` in mounted().
    const currentPage = ref(1);
    const perPage = ref(25);
    const pageOptions = [10, 25, 50, 100];
    const curation_selected = ref(false);
    const curator_mode = ref(0);
    const user = ref({ ...EMPTY_USER });

    // Re-fetch the table when the curator-mode toggle flips. This watch
    // intentionally lives in `setup()` (not `watch:`) so it composes
    // cleanly with the `useReviewData` reactive surface.
    watch(curation_selected, (next) => {
      void data.loadReReviewData(next);
    });

    // Reset to page 1 whenever the filter result set changes shape — this
    // replaces the prior `watch.filteredItems` + `onFiltered` interplay.
    watch(filters.filteredItems, () => {
      currentPage.value = 1;
    });

    return {
      // i18n + design tokens
      makeToast,
      ...colorAndSymbols,
      ...text,

      // a11y
      a11yMessage,
      a11yPoliteness,
      announce,

      // form composables (re-exposed for template)
      statusForm,
      statusFormData,
      statusFormLoading,
      statusSaving: statusEdit.saving,
      statusFormHasChanges,
      reviewForm,
      reviewFormData,
      reviewFormLoading,
      reviewSaving: reviewEdit.saving,
      reviewFormHasChanges,
      reviewVariationZones,

      // edit sessions
      reviewEdit,
      statusEdit,

      // useReviewData state
      items: data.items,
      isBusy: data.isBusy,
      loading: data.loading,
      // v11.1 finish-hardening fix #3: `filters.filteredItems` is a
      // ComputedRef<T[]> (see useReviewFilters.ts). Wrapping it with
      // `toRef(filteredItems, 'length')` returned a ref *into the ComputedRef
      // wrapper itself* — auto-unwrap then handed BTable the underlying
      // array, not its length. BTable's `total-rows` prop is typed as Number,
      // so the array reached the prop validator and produced a runtime warning
      // ("Invalid prop: type check failed for prop 'totalRows'"). Use a
      // computed() that explicitly reads `.value.length` so the template
      // receives the numeric count BV3's BTable expects.
      totalRows: computed(() => filters.filteredItems.value?.length ?? 0),
      phenotypes_options: data.phenotypes_options,
      variation_ontology_options: data.variation_ontology_options,
      status_options: data.status_options,
      entity_info: data.entity_info,
      review_info: data.review_info,
      status_info: data.status_info,
      loading_status_modal: data.loading_status_modal,
      reviewData: data,

      // useReviewFilters state
      filter: filters.filter,
      filterOn: filters.filterOn,
      sortBy: filters.sortBy,
      categoryFilter: filters.categoryFilter,
      userFilter: filters.userFilter,
      quickFilters: filters.quickFilters,
      activeQuickFilters: filters.activeQuickFilters,
      availableQuickFilters: filters.availableQuickFilters,
      categoryFilterOptions: filters.categoryFilterOptions,
      userFilterOptions: filters.userFilterOptions,
      filteredItems: filters.filteredItems,
      addQuickFilter: filters.addQuickFilter,
      removeQuickFilter: filters.removeQuickFilter,

      // useReviewModals state
      reviewModal: modals.reviewModal,
      statusModal: modals.statusModal,
      submitModal: modals.submitModal,
      approveModal: modals.approveModal,
      refuseModal: modals.refuseModal,
      entity: modals.entity,
      review_approved: modals.review_approved,
      status_approved: modals.status_approved,
      refuse_reason: modals.refuse_reason,
      reviewModals: modals,

      // useReviewActions handle (used by the on*/handle* methods)
      reviewActions: actions,
      reReviewMutating: actions.mutating,

      // Local view state
      currentPage,
      perPage,
      pageOptions,
      curation_selected,
      curator_mode,
      user,

      // Static config
      fields: TABLE_FIELDS,
      legendItems: LEGEND_ITEMS,
    };
  },
  mounted() {
    // v11.0 closeout F2c: session hydration via useAuth() preserves the
    // both-or-neither persistence invariant. If there is no session, keep
    // the default `EMPTY_USER` shape and `curator_mode = 0`.
    const auth = useAuth();
    const sessionUser = auth.user.value;
    if (sessionUser) {
      this.user = sessionUser;
      this.curator_mode =
        this.user.user_role[0] === 'Administrator' || this.user.user_role[0] === 'Curator';
    }
    void this.loadReReviewData();
    void this.reviewData.loadPhenotypesList();
    void this.reviewData.loadVariationOntologyList();
    void this.reviewData.loadStatusList();
  },
  methods: {
    // ---- Modal triggers (template @click handlers) -------------------------

    async infoReview(item) {
      this.statusEdit.close();
      this.reviewModals.setReviewTarget(item);
      // The modal opens only on a finished load, so a review that could not be
      // read can never be saved over.
      await this.openEditor(this.reviewEdit, item, 'review', 'reviewModalRef', async (request) => {
        await this.reviewData.getEntity(item.entity_id);
        if (!request.isCurrent()) return;
        await this.reviewForm.loadReviewData(item.review_id, item.re_review_review_saved);
        if (!request.isCurrent()) return;

        // #608: entity-scoped variation provenance + Curator-gated suggestions.
        // Non-throwing by contract — a pre-#608 API or a 403 on the suggestions
        // route degrades to "no zones", never to a broken review form.
        await this.reviewForm.loadVariationProvenance(item.entity_id);
        if (!request.isCurrent()) return;

        // Review metadata for the modal footer; reports its own failure.
        await this.reviewData.loadReviewInfo(item.review_id, item.re_review_review_saved);
      });
    },
    async infoStatus(item) {
      this.reviewEdit.close();
      this.reviewModals.setStatusTarget(item);
      await this.openEditor(this.statusEdit, item, 'status', 'statusModalRef', async (request) => {
        await this.reviewData.getEntity(item.entity_id);
        if (!request.isCurrent()) return;
        await this.statusForm.loadStatusData(item.status_id, item.re_review_status_saved);
      });
    },
    async openEditor(session, item, label, modalRef, load) {
      try {
        const ready = await session.open(item, (_item, request) => {
          this.reviewData.resetEntityContext();
          return load(request);
        });
        if (ready) this.$refs[modalRef]?.show();
      } catch (e) {
        this.makeToast(e, `Could not load the ${label}`, 'danger');
        this.announce(`Could not load the ${label}`, 'assertive');
      }
    },
    infoSubmit(item) {
      this.reviewModals.openSubmit(item);
      this.$refs.submitModalRef?.show();
    },
    infoApprove(item) {
      this.reviewModals.openApprove(item);
      this.$refs.approveModalRef?.show();
    },
    infoRefuse(item) {
      this.reviewModals.openRefuse(item);
      this.$refs.refuseModalRef?.show();
    },

    // ---- Wizard form submissions (BModal @ok wiring) -----------------------

    async submitStatusChange() {
      await this.saveEditor(this.statusEdit, this.statusForm, 'status', 'statusModalRef', (rowId) =>
        this.statusForm.submitForm(this.statusFormData.status_id != null, true, false, rowId)
      );
    },
    async submitReviewChange() {
      // Decide create-vs-update from the review the FORM loaded, not from
      // `review_info` — `loadReviewInfo()` swallows its errors and the modal
      // opens anyway, so a failed metadata fetch used to leave `review_id`
      // null, flip this to a POST, and mint a DUPLICATE review for an entity
      // that already had one. `loadReviewData()` is atomic, so `reviewId` is
      // always the id this modal was opened with.
      await this.saveEditor(this.reviewEdit, this.reviewForm, 'review', 'reviewModalRef', (rowId) =>
        this.reviewForm.submitForm(this.reviewForm.reviewId.value != null, true, rowId)
      );
    },
    async saveEditor(session, form, label, modalRef, submit) {
      try {
        const saved = await session.save(async (row) => {
          const savedId = await submit(row.re_review_entity_id);
          this.reviewData.updateRow(row.re_review_entity_id, {
            ...(savedId === null ? {} : { [`${label}_id`]: savedId }),
            [`re_review_${label}_saved`]: 1,
          });
        });
        if (!saved) return;
      } catch (e) {
        this.makeToast(e, 'Error', 'danger');
        this.announce(`Failed to submit ${label}`, 'assertive');
        return;
      }
      const message = `${label === 'review' ? 'Review' : 'Status'} submitted successfully`;
      this.makeToast(message, 'Success', 'success');
      this.announce(message);
      session.close();
      form.resetForm();
      this.$refs[modalRef]?.hide();
      await this.loadReReviewData();
    },

    // ---- Re-review mutations (BModal @ok handlers) -------------------------

    async loadReReviewData() {
      await this.reviewData.loadReReviewData(this.curation_selected);
    },
    /**
     * Runs a confirmed re-review action. The modal closes and success is
     * announced only when it worked; `useReviewActions` reports a failure, and
     * the modal stays open so the action can be retried.
     *
     * @returns {Promise<boolean>} whether the action went through
     */
    async confirmAction(run, { success, failure, modalRef }) {
      if (this.reviewActions.mutating.value) return false;
      if (!(await run())) {
        this.announce(failure, 'assertive');
        return false;
      }
      this.makeToast(success, 'Success', 'success');
      this.announce(success);
      if (modalRef) this.$refs[modalRef]?.hide();
      await this.loadReReviewData();
      return true;
    },
    async handleSubmitOk() {
      const id = this.entity[0].re_review_entity_id;
      await this.confirmAction(() => this.reviewActions.submitReReviewEntity(id), {
        success: 'Re-review submitted for approval',
        failure: 'Failed to submit re-review',
        modalRef: 'submitModalRef',
      });
    },
    async handleApproveOk() {
      const decision = { status_ok: this.status_approved, review_ok: this.review_approved };
      if (!decision.status_ok && !decision.review_ok) return;
      const row = this.entity[0];
      const id = row.re_review_entity_id;
      const approved = [decision.review_ok && 'Review', decision.status_ok && 'Status']
        .filter(Boolean)
        .join(' and ');
      // The approval closes the re-review row, so say where the other draft went.
      const other = decision.review_ok ? 'status' : 'review';
      const draftLeft =
        !(decision.review_ok && decision.status_ok) && row[`re_review_${other}_saved`] == 1
          ? `. The ${other} draft is still pending on the Approve ${other} page`
          : '';
      await this.confirmAction(() => this.reviewActions.approveEntity(id, decision), {
        success: `${approved} approved${draftLeft}`,
        failure: 'Failed to approve re-review',
        modalRef: 'approveModalRef',
      });
    },
    async handleRefuseOk() {
      const id = this.entity[0].re_review_entity_id;
      const refused = await this.confirmAction(
        () => this.reviewActions.refuseEntity(id, this.refuse_reason),
        {
          success: 'Re-review refused and flagged for specialist',
          failure: 'Failed to refuse re-review',
          modalRef: 'refuseModalRef',
        }
      );
      if (refused) this.reviewModals.resetRefuseModal();
    },
    async handleUnsetSubmission() {
      const id = this.entity[0].re_review_entity_id;
      await this.confirmAction(() => this.reviewActions.unsubmitEntity(id), {
        success: 'Re-review returned to the reviewer',
        failure: 'Failed to return the re-review',
        modalRef: 'approveModalRef',
      });
    },
    async newBatchApplication() {
      await this.confirmAction(() => this.reviewActions.applyForBatch(), {
        success: 'Batch application sent successfully',
        failure: 'Failed to send batch application',
      });
    },

    // ---- BTable + BModal glue ---------------------------------------------

    handleSortByUpdate(newSortBy) {
      this.sortBy = newSortBy;
    },
    onFiltered(filteredItems) {
      // BTable emits this when its internal filter prop drops rows. The
      // composable already drives `totalRows` from `filteredItems.length`,
      // so we only reset pagination here.
      void filteredItems;
      this.currentPage = 1;
    },
    onReviewModalShow() {
      // Data is loaded by infoReview() before show() is called.
    },
    onStatusModalShow() {
      // Data is loaded by infoStatus() before show() is called.
    },
    hideModal(id) {
      // Backwards-compatible imperative hide-by-id used by tests + a few
      // remaining ad-hoc callers in the template. Looks up the matching
      // sub-component ref by descriptor id.
      const refMap = {
        [this.reviewModal.id]: this.$refs.reviewModalRef,
        [this.statusModal.id]: this.$refs.statusModalRef,
        [this.submitModal.id]: this.$refs.submitModalRef,
        [this.refuseModal.id]: this.$refs.refuseModalRef,
        [this.approveModal.id]: this.$refs.approveModalRef,
      };
      refMap[id]?.hide();
    },

    // ---- Pure helpers ------------------------------------------------------

    truncate(str, n) {
      return Utils.truncate(str, n);
    },
    dateYearAge(date, rounding) {
      return (
        Math.round((Date.now() - Date.parse(date)) / 1000 / 60 / 60 / 24 / 365 / rounding) *
        rounding
      );
    },
  },
};
</script>

<style scoped>
.btn-group-xs > .btn,
.btn-xs {
  padding: 0.25rem 0.4rem;
  font-size: 0.875rem;
  line-height: 0.5;
  border-radius: 0.2rem;
}
.badge-container .badge {
  width: 170px;
  overflow: hidden;
  text-overflow: ellipsis;
  white-space: nowrap;
}
</style>
