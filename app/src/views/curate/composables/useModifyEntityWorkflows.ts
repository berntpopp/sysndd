// app/src/views/curate/composables/useModifyEntityWorkflows.ts
/**
 * Orchestrates the ModifyEntity edit workflows (rename, deactivate, review,
 * status, and the combined Status & Review flow — issues #36 / #37).
 *
 * Extracted from ModifyEntity.vue to keep the thin-shell view under the
 * file-size ceiling. Owns `activeWorkflow`, the per-workflow show/submit
 * handlers, and the combined-flow orchestration; depends on the entity-info,
 * autocomplete, mutations, and status-form composables passed in.
 *
 * A workflow belongs to the entity it was opened for. Selecting another entity
 * closes it, and any step that would throw edits away asks first.
 */

import { computed, type Ref } from 'vue';
import { useCombinedStatusReview } from './useCombinedStatusReview';
import { useDiscardPrompt } from './useDiscardPrompt';
import { reviewRefsDraftSource, statusFormDraftSource } from './editorDraftSources';
import { useEditorDraft } from './useEditorDraft';
import { useEditSession } from './useEditSession';
import useVariationProvenanceZones from './useVariationProvenanceZones';
import type { useEntityInfo } from './useEntityInfo';
import type { useEntityAutocomplete } from './useEntityAutocomplete';
import type { useEntityMutations } from './useEntityMutations';
import type useStatusForm from './useStatusForm';

export type WorkflowKind = 'rename' | 'deactivate' | 'review' | 'status' | 'combined';

export interface UseModifyEntityWorkflowsDeps {
  info: ReturnType<typeof useEntityInfo>;
  search: ReturnType<typeof useEntityAutocomplete>;
  mutations: ReturnType<typeof useEntityMutations>;
  statusForm: ReturnType<typeof useStatusForm>;
  deactivate_check: Ref<boolean>;
  replace_check: Ref<boolean>;
  onToast: (...args: unknown[]) => void;
  announce: (msg: string, politeness?: 'polite' | 'assertive') => void;
}

interface WorkflowTarget {
  workflow: WorkflowKind;
  /** The selected entity as it was when the workflow opened. */
  entity: Record<string, any>;
}

export function useModifyEntityWorkflows(deps: UseModifyEntityWorkflowsDeps) {
  const { info, search, mutations, statusForm, deactivate_check, replace_check } = deps;
  const { onToast, announce } = deps;

  // #612: the three-zone provenance picker for BOTH ModifyEntity workflows.
  // Bound to the same `select_variation` the picker itself edits, so the zones
  // and the tree select can never disagree about what is submitted.
  const variationZones = useVariationProvenanceZones({
    selectedTags: info.select_variation,
    confirmedTags: info.confirmed_variation_tags,
  });

  const session = useEditSession<WorkflowTarget>();
  const discardPrompt = useDiscardPrompt();
  const activeWorkflow = computed(() => session.target.value?.workflow ?? null);

  const combined = useCombinedStatusReview(
    {
      hasReviewChanges: info.hasReviewChanges,
      hasStatusChanges: statusForm.hasChanges,
      getReviewArgs: reviewArgs,
      submitReview: (args) => mutations.postReview(args as never),
      submitStatus: (isUpdate, reReview, directApproval) =>
        statusForm.submitForm(isUpdate, reReview, directApproval),
    },
    {
      onToast,
      onAnnounce: announce,
      setSubmittingState: (state) => mutations.setSubmittingState(state),
    }
  );

  /** The record to keep a draft for while one of the given workflows is open. */
  const openIn = (kinds: WorkflowKind[], recordId: () => unknown) => () => {
    const target = session.target.value;
    if (!target || !kinds.includes(target.workflow)) return null;
    return { entityId: target.entity.entity_id, recordId: recordId() };
  };
  const reviewDraft = useEditorDraft({
    ...reviewRefsDraftSource({
      info: info.review_info,
      phenotypes: info.select_phenotype,
      variationOntology: info.select_variation,
      variationConfirmed: info.confirmed_variation_tags,
      publications: info.select_additional_references,
      genereviews: info.select_gene_reviews,
    }),
    isDirty: combined.hasUnsavedReview,
    session,
    record: openIn(['review', 'combined'], () => info.review_info.value.review_id),
    makeToast: onToast,
  });
  const statusDraft = useEditorDraft({
    ...statusFormDraftSource(statusForm),
    session,
    record: openIn(['status', 'combined'], () => statusForm.formData.status_id),
    makeToast: onToast,
  });

  const isDirty = computed(() => {
    switch (activeWorkflow.value) {
      case 'rename':
        return Boolean(search.ontology_input.value);
      case 'deactivate':
        return deactivate_check.value;
      case 'review':
        return info.hasReviewChanges.value;
      case 'status':
        return statusForm.hasChanges.value;
      case 'combined':
        return combined.canSubmit.value;
      default:
        return false;
    }
  });

  const isBusy = computed(() => session.saving.value || Boolean(mutations.submitting.value));

  /** False while the workflow is loading, failed to load, is saving or is incomplete. */
  const canSubmitWorkflow = computed(() => {
    if (!session.canSave.value || isBusy.value) return false;
    switch (activeWorkflow.value) {
      case 'rename':
        return Boolean(search.ontology_input.value);
      case 'deactivate':
        return (
          deactivate_check.value &&
          (!replace_check.value || Boolean(search.replace_entity_input.value))
        );
      default:
        return true;
    }
  });

  /**
   * Runs `proceed` now, or after the curator agreed to discard unsaved edits.
   * `stay` undoes what already happened on screen when they keep editing.
   */
  async function leaveWorkflow(proceed: () => unknown, stay?: () => unknown): Promise<void> {
    if (isBusy.value) return;
    if (isDirty.value) {
      discardPrompt.ask(proceed, stay);
      return;
    }
    await proceed();
  }

  function setReplaceCheck(value: boolean): void {
    replace_check.value = value;
    // A replacement that is no longer shown must not be submitted.
    if (!value) clearReplacement();
  }

  function setDeactivateCheck(value: boolean): void {
    deactivate_check.value = value;
    if (!value) setReplaceCheck(false);
  }

  function clearReplacement(): void {
    search.replace_entity_input.value = null;
    search.replace_entity_display.value = '';
    // Clear stale autocomplete results so the dropdown doesn't open with
    // leftover suggestions from a previous deactivation attempt.
    search.replace_entity_search_results.value = [];
    search.replace_entity_search_loading.value = false;
  }

  /** Closes the workflow and forgets everything entered in it. */
  function closeWorkflow(): void {
    if (!session.close()) return;
    combined.reset();
    statusForm.resetForm();
    info.resetReview();
    variationZones.reset();
    setDeactivateCheck(false);
    search.ontology_input.value = null;
    search.ontology_display.value = '';
    search.ontology_search_results.value = [];
  }

  function clearActiveWorkflow(): Promise<void> {
    return leaveWorkflow(closeWorkflow);
  }

  function openWorkflow(
    workflow: WorkflowKind,
    load: (entityId: number) => Promise<unknown> = async () => undefined
  ): Promise<void> {
    return leaveWorkflow(async () => {
      closeWorkflow();
      const entity = { ...info.entity_info.value };
      try {
        await session.open({ workflow, entity }, () => load(entity.entity_id));
      } catch (e) {
        onToast(e, 'Error', 'danger');
      }
    });
  }

  // The zone picker is additive decoration: a failed or forbidden provenance
  // read degrades to "no zones" and never blocks the curation form.
  const loadReviewWithZones = (entityId: number) =>
    Promise.all([info.loadReview(entityId), variationZones.loadForEntity(entityId)]);

  const showEntityRename = () => openWorkflow('rename');
  const showEntityDeactivate = () => openWorkflow('deactivate');
  const showReviewModify = () => openWorkflow('review', loadReviewWithZones);
  const showStatusModify = () => openWorkflow('status', statusForm.loadStatusByEntity);
  // Combined Status & Review workflow (issue #36): load BOTH the review and the
  // status so the curator can edit them together in one panel.
  const showCombinedModify = () =>
    openWorkflow('combined', (entityId) =>
      Promise.all([loadReviewWithZones(entityId), statusForm.loadStatusByEntity(entityId)])
    );

  /** Opens the workflow again after its data could not be loaded. */
  function retryWorkflow(): Promise<void> {
    switch (activeWorkflow.value) {
      case 'review':
        return showReviewModify();
      case 'status':
        return showStatusModify();
      case 'combined':
        return showCombinedModify();
      default:
        return Promise.resolve();
    }
  }

  function reviewArgs() {
    return {
      review_info: info.review_info.value,
      select_phenotype: info.select_phenotype.value,
      select_variation: info.select_variation.value,
      // Shared by the inline review workflow and the combined one, so neither
      // can drop a curator's confirmation.
      provenance_action_for: variationZones.provenanceActionFor,
      select_additional_references: info.select_additional_references.value,
      select_gene_reviews: info.select_gene_reviews.value,
    };
  }

  function clearSelection(): void {
    closeWorkflow();
    info.reset();
    search.clearAll();
  }

  /**
   * Runs one submit. The selection is cleared only after `write` succeeded; a
   * failure (already reported by the writer) keeps the form for a retry.
   */
  async function submitWorkflow(
    workflow: WorkflowKind,
    write: (target: WorkflowTarget) => Promise<unknown>
  ): Promise<void> {
    if (activeWorkflow.value !== workflow || !canSubmitWorkflow.value) return;
    try {
      if (!(await session.save(write))) return;
    } catch {
      return;
    }
    clearSelection();
  }

  function onSubmitRename(): Promise<void> {
    return submitWorkflow('rename', ({ entity }) =>
      mutations.rename({ entity_info: entity, ontology_input: search.ontology_input.value })
    );
  }

  function onSubmitDeactivate(): Promise<void> {
    return submitWorkflow('deactivate', ({ entity }) =>
      mutations.deactivate({
        entity_info: entity,
        deactivate_check: deactivate_check.value,
        replace_entity_input: replace_check.value ? search.replace_entity_input.value : null,
      })
    );
  }

  async function onSubmitReview(): Promise<void> {
    if (session.canSave.value && !info.hasReviewChanges.value) {
      closeWorkflow();
      return;
    }
    await submitWorkflow('review', () => mutations.submitReview(reviewArgs()));
  }

  async function onSubmitStatus(): Promise<void> {
    if (session.canSave.value && !statusForm.hasChanges.value) {
      closeWorkflow();
      return;
    }
    await submitWorkflow('status', async () => {
      mutations.setSubmittingState('status');
      try {
        await statusForm.submitForm(false, false);
        onToast('Status submitted successfully', 'Success', 'success');
        announce('Status submitted successfully');
      } catch (e) {
        onToast(e, 'Error', 'danger');
        announce('Failed to submit status', 'assertive');
        throw e;
      } finally {
        mutations.setSubmittingState(null);
      }
    });
  }

  async function onSubmitCombined(): Promise<void> {
    if (session.canSave.value && !combined.canSubmit.value) {
      closeWorkflow();
      return;
    }
    // The composable reports success and failure of both parts and threads the
    // (server-re-checked) direct-approval flag through both write paths.
    await submitWorkflow('combined', combined.submit);
  }

  async function selectEntity(entityId: number | null): Promise<void> {
    closeWorkflow();
    info.reset();
    search.entity_loaded.value = false;
    search.onEntitySelected(entityId);
    if (!entityId) return;
    await info.loadEntity(entityId);
    if (info.entity_info.value?.entity_id) {
      search.entity_loaded.value = true;
    }
  }

  async function onEntitySelected(entityId: number | null): Promise<void> {
    // The search box hands ids over as text.
    const isSame = Number(entityId) === Number(search.modify_entity_input.value);
    if (entityId && isSame && search.entity_loaded.value) return;

    const previousLabel = search.entity_display.value;
    await leaveWorkflow(
      () => selectEntity(entityId),
      () => {
        search.entity_display.value = previousLabel;
      }
    );
  }

  return {
    activeWorkflow,
    activeWorkflowLoading: session.loading,
    workflowLoadFailed: session.failed,
    canSubmitWorkflow,
    // #612: passed to both workflow components so the zone picker renders
    // wherever ModifyEntity offers the variation-ontology select.
    variationZones,
    // Unsaved text of an earlier session, offered above the open workflow.
    reviewDraft,
    statusDraft,
    combinedDirectApproval: combined.directApproval,
    discardPending: discardPrompt.discardPending,
    confirmDiscard: discardPrompt.confirmDiscard,
    cancelDiscard: discardPrompt.cancelDiscard,
    setDeactivateCheck,
    setReplaceCheck,
    clearActiveWorkflow,
    retryWorkflow,
    showEntityRename,
    showEntityDeactivate,
    showReviewModify,
    showStatusModify,
    showCombinedModify,
    onSubmitRename,
    onSubmitDeactivate,
    onSubmitReview,
    onSubmitStatus,
    onSubmitCombined,
    onEntitySelected,
  };
}

export default useModifyEntityWorkflows;
