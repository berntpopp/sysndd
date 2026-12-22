<!-- views/curate/ModifyEntity.vue — thin orchestration shell -->
<template>
  <AuthenticatedPageShell
    title="Modify Entity"
    description="Search for an entity, review the selected summary, then choose the edit workflow."
    content-class="authenticated-route-content"
    full-width
  >
    <div class="modify-entity-page">
      <BContainer fluid class="px-0">
        <div class="modify-entity-layout">
          <aside class="modify-entity-rail" aria-label="Entity modification controls">
            <section
              class="modify-entity-section modify-entity-section--search"
              aria-labelledby="modify-entity-search-title"
            >
              <div class="modify-entity-section__header">
                <h2 id="modify-entity-search-title">Find Entity</h2>
                <span
                  v-if="!entity_search_loading && entity_search_results.length"
                  class="modify-entity-chip"
                >
                  {{ entity_search_results.length }}
                  {{ entity_search_results.length === 1 ? 'result' : 'results' }}
                </span>
              </div>

              <EntitySearchPanel
                :model-value="modify_entity_input"
                :display-value="entity_display"
                :search-results="entity_search_results"
                :loading="entity_search_loading"
                :disabled="!!submitting"
                @update:model-value="onEntitySelected"
                @update:display-value="entity_display = $event"
                @search="searchEntity"
              />
            </section>
          </aside>

          <section
            class="modify-entity-section modify-entity-section--selection"
            aria-labelledby="modify-entity-selected-title"
          >
            <div class="modify-entity-section__header">
              <div>
                <h2 id="modify-entity-selected-title">Current Selection</h2>
              </div>
            </div>

            <EntityInfoHeader
              v-if="entity_loaded && entity_info.entity_id"
              :entity="entity_info"
              :stoplights-style="stoplights_style"
              :ndd-icon-style="ndd_icon_style"
              :ndd-icon="ndd_icon"
            />

            <div
              v-if="entity_loaded && entity_info.entity_id"
              class="modify-entity-workflow"
              aria-labelledby="modify-entity-workflow-title"
            >
              <div class="modify-entity-workflow__header">
                <h3 id="modify-entity-workflow-title">Edit Workflow</h3>
                <p>Pick one focused task. The form stays attached to this entity context.</p>
              </div>
              <div class="modify-entity-actions" aria-label="Edit workflow options">
                <BButton
                  class="modify-entity-actions__primary"
                  size="sm"
                  :variant="activeWorkflow === 'combined' ? 'primary' : 'outline-primary'"
                  :disabled="!entity_loaded || !!submitting"
                  aria-label="Modify status and review together"
                  @click="showCombinedModify"
                >
                  <BSpinner v-if="submitting === 'combined'" small class="me-1" />
                  <template v-else>
                    <i class="bi bi-stoplights" aria-hidden="true" />
                    <i class="bi bi-clipboard-plus" aria-hidden="true" />
                  </template>
                  Status &amp; Review
                </BButton>

                <BButton
                  size="sm"
                  :variant="activeWorkflow === 'rename' ? 'primary' : 'outline-primary'"
                  :disabled="!entity_loaded || !!submitting"
                  aria-label="Rename disease"
                  @click="showEntityRename"
                >
                  <BSpinner v-if="submitting === 'rename'" small class="me-1" />
                  <template v-else>
                    <i class="bi bi-pen" aria-hidden="true" />
                    <i class="bi bi-link" aria-hidden="true" />
                  </template>
                  Rename disease
                </BButton>

                <BButton
                  size="sm"
                  :variant="activeWorkflow === 'deactivate' ? 'danger' : 'outline-danger'"
                  :disabled="!entity_loaded || !!submitting"
                  aria-label="Deactivate entity"
                  @click="showEntityDeactivate"
                >
                  <BSpinner v-if="submitting === 'deactivate'" small class="me-1" />
                  <template v-else>
                    <i class="bi bi-x" aria-hidden="true" />
                    <i class="bi bi-link" aria-hidden="true" />
                  </template>
                  Deactivate entity
                </BButton>

                <BButton
                  size="sm"
                  :variant="activeWorkflow === 'review' ? 'primary' : 'outline-primary'"
                  :disabled="!entity_loaded || !!submitting"
                  aria-label="Modify review"
                  @click="showReviewModify"
                >
                  <BSpinner v-if="submitting === 'review'" small class="me-1" />
                  <template v-else>
                    <i class="bi bi-pen" aria-hidden="true" />
                    <i class="bi bi-clipboard-plus" aria-hidden="true" />
                  </template>
                  Modify review
                </BButton>

                <BButton
                  size="sm"
                  :variant="activeWorkflow === 'status' ? 'primary' : 'outline-primary'"
                  :disabled="!entity_loaded || !!submitting"
                  aria-label="Modify status"
                  @click="showStatusModify"
                >
                  <BSpinner v-if="submitting === 'status'" small class="me-1" />
                  <template v-else>
                    <i class="bi bi-pen" aria-hidden="true" />
                    <i class="bi bi-stoplights" aria-hidden="true" />
                  </template>
                  Modify status
                </BButton>
              </div>

              <DraftRestoreNotice :draft="reviewDraft" label="review" :disabled="!!submitting" />
              <DraftRestoreNotice :draft="statusDraft" label="status" :disabled="!!submitting" />

              <BAlert
                v-if="workflowLoadFailed"
                :model-value="true"
                variant="danger"
                class="mt-3 mb-0"
              >
                <p class="mb-2">The data for this entity could not be loaded.</p>
                <BButton size="sm" variant="outline-danger" @click="retryWorkflow">
                  Try again
                </BButton>
                <BButton size="sm" variant="link" @click="clearActiveWorkflow">Cancel</BButton>
              </BAlert>

              <InlineEntityWorkflow
                v-else-if="activeWorkflow && activeWorkflow !== 'combined'"
                :workflow="activeWorkflow"
                :loading="activeWorkflowLoading"
                :submitting="submitting"
                :submit-disabled="!canSubmitWorkflow"
                :ontology-display="ontology_display"
                :ontology-input="ontology_input"
                :ontology-search-results="ontology_search_results"
                :ontology-search-loading="ontology_search_loading"
                :ontology-no-results-message="ontologyNoResultsMessage"
                :deactivate-check="deactivate_check"
                :replace-check="replace_check"
                :replace-display="replace_entity_display"
                :replace-entity-input="replace_entity_input"
                :replace-search-results="replace_entity_search_results"
                :replace-search-loading="replace_entity_search_loading"
                :review="review_info"
                :select-phenotype="select_phenotype"
                :select-variation="select_variation"
                :select-additional-references="select_additional_references"
                :select-gene-reviews="select_gene_reviews"
                :phenotype-options="phenotypes_options ?? []"
                :variation-options="variation_ontology_options ?? []"
                :variation-zones="variationZones"
                :status-options="status_options"
                :status-options-loading="status_options_loading"
                :form-data="statusFormData"
                @update:ontology-display="ontology_display = $event"
                @search-ontology="searchOntology"
                @select-ontology="onOntologySelected"
                @update:deactivate-check="setDeactivateCheck"
                @update:replace-check="setReplaceCheck"
                @update:replace-display="replace_entity_display = $event"
                @search-replacement="searchReplacementEntity"
                @select-replacement="onReplacementEntitySelected"
                @update:review="review_info = $event"
                @update:select-phenotype="select_phenotype = $event"
                @update:select-variation="select_variation = $event"
                @update:select-additional-references="select_additional_references = $event"
                @update:select-gene-reviews="select_gene_reviews = $event"
                @update:form-data="Object.assign(statusFormData, $event)"
                @submit-rename="onSubmitRename"
                @submit-deactivate="onSubmitDeactivate"
                @submit-review="onSubmitReview"
                @submit-status="onSubmitStatus"
                @cancel="clearActiveWorkflow"
              />

              <CombinedStatusReviewWorkflow
                v-else-if="activeWorkflow === 'combined'"
                :loading="activeWorkflowLoading"
                :submitting="submitting"
                :submit-disabled="!canSubmitWorkflow"
                :review="review_info"
                :select-phenotype="select_phenotype"
                :select-variation="select_variation"
                :select-additional-references="select_additional_references"
                :select-gene-reviews="select_gene_reviews"
                :phenotype-options="phenotypes_options ?? []"
                :variation-options="variation_ontology_options ?? []"
                :variation-zones="variationZones"
                :status-options="status_options"
                :status-options-loading="status_options_loading"
                :form-data="statusFormData"
                :direct-approval="combinedDirectApproval"
                :can-direct-approve="isCurator"
                @update:review="review_info = $event"
                @update:select-phenotype="select_phenotype = $event"
                @update:select-variation="select_variation = $event"
                @update:select-additional-references="select_additional_references = $event"
                @update:select-gene-reviews="select_gene_reviews = $event"
                @update:form-data="Object.assign(statusFormData, $event)"
                @update:direct-approval="combinedDirectApproval = $event"
                @submit="onSubmitCombined"
                @cancel="clearActiveWorkflow"
              />
            </div>

            <p
              v-else
              class="modify-entity-empty-state modify-entity-empty-state--compact"
              role="status"
            >
              Select an entity to see its summary and edit options.
            </p>
          </section>
        </div>

        <!-- Undoing a deactivation is Administrator-only (#711); re-checked server-side. -->
        <ReactivateEntityPanel v-if="isAdministrator" />

        <!-- AriaLiveRegion for screen reader announcements -->
        <AriaLiveRegion :message="a11yMessage" :politeness="a11yPoliteness" />

        <!-- Confirm discard unsaved changes dialog -->
        <ConfirmDiscardDialog
          ref="confirmDiscardDialogRef"
          modal-id="modify-entity-confirm-discard"
          @discard="confirmDiscard"
          @keep-editing="cancelDiscard"
        />
      </BContainer>
    </div>
  </AuthenticatedPageShell>
</template>

<script lang="ts">
import AuthenticatedPageShell from '@/components/layout/AuthenticatedPageShell.vue';
import { computed, defineComponent, ref, watch } from 'vue';
import { useToast, useColorAndSymbols, useAriaLive } from '@/composables';
import { useAuth } from '@/composables/useAuth';
import useStatusForm from './composables/useStatusForm';
import { useEntityAutocomplete } from './composables/useEntityAutocomplete';
import { useEntityInfo } from './composables/useEntityInfo';
import { useEntityMutations } from './composables/useEntityMutations';
import { useModifyEntityLookups } from './composables/useModifyEntityLookups';
import { useModifyEntityWorkflows } from './composables/useModifyEntityWorkflows';

import EntityInfoHeader from './components/EntityInfoHeader.vue';
import EntitySearchPanel from './components/EntitySearchPanel.vue';
import DraftRestoreNotice from './components/DraftRestoreNotice.vue';
import InlineEntityWorkflow from './components/InlineEntityWorkflow.vue';
import ReactivateEntityPanel from './components/ReactivateEntityPanel.vue';
import CombinedStatusReviewWorkflow from './components/CombinedStatusReviewWorkflow.vue';
import AriaLiveRegion from '@/components/accessibility/AriaLiveRegion.vue';
import ConfirmDiscardDialog from '@/components/ui/ConfirmDiscardDialog.vue';

export default defineComponent({
  name: 'ModifyEntity',
  components: {
    AuthenticatedPageShell,
    EntityInfoHeader,
    EntitySearchPanel,
    DraftRestoreNotice,
    InlineEntityWorkflow,
    ReactivateEntityPanel,
    CombinedStatusReviewWorkflow,
    AriaLiveRegion,
    ConfirmDiscardDialog,
  },
  setup() {
    const { makeToast } = useToast();
    const colorAndSymbols = useColorAndSymbols();
    const { message: a11yMessage, politeness: a11yPoliteness, announce } = useAriaLive();

    // Cast makeToast to the composables' broader (...unknown[]) signature.
    // makeToast's full typed signature differs from the (...args: unknown[]) =&gt; void
    // expected by the composable interface (TOAST-SHIM cohort).
    const toastFn = makeToast as unknown as (...args: unknown[]) => void;
    const info = useEntityInfo({ onToast: toastFn });
    const search = useEntityAutocomplete({
      onToast: toastFn,
      getCurrentEntityId: () => info.entity_info.value.entity_id,
    });
    const mutations = useEntityMutations({ onToast: toastFn, onAnnounce: announce });
    const statusForm = useStatusForm();
    const { hasMinRole } = useAuth();

    // Direct approval is a Curator+ action (mirrors entity-create + the
    // /approve endpoints). The toggle is hidden for non-permitted roles and
    // re-checked server-side, so this is visibility only — never trust it.
    const isCurator = computed(() => hasMinRole('Curator'));
    const isAdministrator = computed(() => hasMinRole('Administrator'));

    // Local modal-specific state not owned by composables
    const deactivate_check = ref(false);
    const replace_check = ref(false);

    // Workflow orchestration (rename / deactivate / review / status / combined).
    const workflows = useModifyEntityWorkflows({
      info,
      search,
      mutations,
      statusForm,
      deactivate_check,
      replace_check,
      onToast: toastFn,
      announce,
    });

    // Tree options (app-global lookup data loaded once on mount)
    const {
      phenotypes_options,
      variation_ontology_options,
      status_options,
      status_options_loading,
    } = useModifyEntityLookups({ onToast: toastFn });

    // ConfirmDiscardDialog ref — needed to programmatically show it
    const confirmDiscardDialogRef = ref<any>(null);

    watch(
      () => workflows.discardPending.value,
      (pending) => {
        if (pending) {
          confirmDiscardDialogRef.value?.show();
        } else {
          confirmDiscardDialogRef.value?.hide();
        }
      }
    );

    return {
      // entity info composable
      ...info,
      // search composable
      ...search,
      // mutations composable
      ...mutations,
      // workflow orchestration (rename/deactivate/review/status/combined)
      ...workflows,
      // statusForm composable
      statusFormData: statusForm.formData,
      hasStatusChanges: statusForm.hasChanges,
      // combined status & review workflow (#36/#37)
      isCurator,
      isAdministrator,
      // local state
      deactivate_check,
      replace_check,
      // tree options
      phenotypes_options,
      variation_ontology_options,
      status_options,
      status_options_loading,
      // a11y
      a11yMessage,
      a11yPoliteness,
      announce,
      // color/symbols
      ...colorAndSymbols,
      // backward-compat aliases (used by existing specs)
      submitEntityRename: workflows.onSubmitRename,
      submitEntityDeactivation: workflows.onSubmitDeactivate,
      // ref for confirm dialog
      confirmDiscardDialogRef,
      // static data
      makeToast,
    };
  },
});
</script>

<style scoped src="./ModifyEntity.styles.css"></style>
