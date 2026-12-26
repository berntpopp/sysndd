<!-- components/review/EditReviewModal.vue -->
<!--
  Edit-review modal. The audit-trail footer block is wired for the Phase E.E5
  assertion at ApproveReview.spec.ts line 491 — do NOT rename the
  `data-testid="review-audit-trail-user-role"` attribute.
-->
<template>
  <BModal
    :id="modalId"
    ref="modalRef"
    size="xl"
    centered
    ok-title="Submit"
    no-close-on-esc
    no-close-on-backdrop
    header-class="border-bottom-0 pb-0"
    footer-class="border-top-0 pt-0"
    header-close-label="Close"
    :busy="loading || saving"
    @ok="
      $event.preventDefault();
      $emit('ok');
    "
    @hide="onHide"
  >
    <template #title>
      <div class="d-flex align-items-center">
        <i class="bi bi-pencil-square me-2 text-primary" />
        <span class="fw-semibold">Edit Review</span>
      </div>
    </template>

    <template #footer="{ ok, cancel }">
      <div class="w-100 d-flex justify-content-between align-items-center">
        <div
          class="d-flex align-items-center gap-2 text-muted small"
          data-testid="review-audit-trail"
        >
          <span
            v-if="reviewInfo.review_user_name"
            class="d-flex align-items-center gap-1"
            data-testid="review-audit-trail-user"
          >
            <i :class="'bi bi-' + (userIcon[reviewInfo.review_user_role] || 'person')" />
            <span data-testid="review-audit-trail-user-name">
              {{ reviewInfo.review_user_name }}
            </span>
            <span class="text-muted">·</span>
            <span data-testid="review-audit-trail-user-role">
              {{ reviewInfo.review_user_role }}
            </span>
          </span>
          <span v-if="entityInfo.category" class="d-flex align-items-center gap-1">
            <span class="text-muted">·</span>
            <CategoryIcon :category="entityInfo.category" size="sm" :show-title="true" />
          </span>
        </div>
        <div class="d-flex gap-2">
          <BButton variant="outline-secondary" :disabled="saving" @click="cancel()">
            Cancel
          </BButton>
          <BButton variant="primary" :disabled="loading || loadFailed || saving" @click="ok()">
            <BSpinner v-if="saving" small class="me-1" />
            <i v-else class="bi bi-check-lg me-1" />
            Save Review
          </BButton>
        </div>
      </div>
    </template>

    <BAlert v-if="loadFailed" :model-value="true" variant="danger">
      This review could not be loaded, so it cannot be edited. Close this window and try again.
    </BAlert>
    <DraftRestoreNotice :draft="draft" label="review" :disabled="saving" />

    <div class="bg-light rounded-3 p-3 mb-4">
      <h6 class="text-muted mb-2 small text-uppercase fw-semibold">
        <i class="bi bi-info-circle me-1" />
        Entity Details
      </h6>
      <div class="d-flex flex-wrap gap-2">
        <EntityBadge
          v-if="reviewInfo.entity_id"
          :entity-id="reviewInfo.entity_id"
          :link-to="'/Entities/' + reviewInfo.entity_id"
          size="sm"
        />
        <GeneBadge
          :symbol="entityInfo.symbol"
          :hgnc-id="entityInfo.hgnc_id"
          :link-to="'/Genes/' + entityInfo.hgnc_id"
          size="sm"
        />
        <DiseaseBadge
          :name="entityInfo.disease_ontology_name"
          :ontology-id="entityInfo.disease_ontology_id_version"
          :link-to="
            '/Ontology/' + (entityInfo.disease_ontology_id_version || '').replace(/_.+/g, '')
          "
          :max-length="35"
          size="sm"
        />
        <InheritanceBadge
          :full-name="entityInfo.hpo_mode_of_inheritance_term_name"
          :hpo-term="entityInfo.hpo_mode_of_inheritance_term"
          size="sm"
        />
      </div>
    </div>

    <h6 class="text-muted border-bottom pb-2 mb-3">
      <i class="bi bi-journal-text me-2" />
      Review Information
    </h6>

    <ReviewEditForm
      v-if="!loadFailed"
      :loading="loading || saving"
      :review-info="reviewInfo"
      :phenotype-options="phenotypeOptions"
      :variation-options="variationOptions"
      :variation-zones="variationZones"
      :select-phenotype="selectPhenotype"
      :select-variation="selectVariation"
      :select-additional-references="selectAdditionalReferences"
      :select-gene-reviews="selectGeneReviews"
      :tag-validator="tagValidator"
      @submit="$emit('ok')"
      @update:review-info="$emit('update:reviewInfo', $event)"
      @update:select-phenotype="$emit('update:selectPhenotype', $event)"
      @update:select-variation="$emit('update:selectVariation', $event)"
      @update:select-additional-references="$emit('update:selectAdditionalReferences', $event)"
      @update:select-gene-reviews="$emit('update:selectGeneReviews', $event)"
    />
  </BModal>
</template>

<script setup lang="ts">
import { ref, type PropType } from 'vue';
import DraftRestoreNotice from '@/views/curate/components/DraftRestoreNotice.vue';
import type { EditorDraft } from '@/views/curate/composables/useEditorDraft';
import { holdOpenWhile, type ModalHideEvent } from '@/utils/modalEvents';
import EntityBadge from '@/components/ui/EntityBadge.vue';
import GeneBadge from '@/components/ui/GeneBadge.vue';
import DiseaseBadge from '@/components/ui/DiseaseBadge.vue';
import InheritanceBadge from '@/components/ui/InheritanceBadge.vue';
import CategoryIcon from '@/components/ui/CategoryIcon.vue';
import ReviewEditForm from '@/components/review/ReviewEditForm.vue';
import type { VariationProvenanceZonesApi } from '@/views/curate/composables/useVariationProvenanceZones';

export interface ReviewInfoShape {
  synopsis?: string | null;
  comment?: string | null;
  review_id?: number | null;
  entity_id?: number | null;
  review_user_name?: string | null;
  review_user_role?: string | null;
}

export interface EntityInfoShape {
  entity_id?: number;
  symbol?: string;
  hgnc_id?: string;
  disease_ontology_id_version?: string;
  disease_ontology_name?: string;
  hpo_mode_of_inheritance_term_name?: string;
  hpo_mode_of_inheritance_term?: string;
  category?: string;
}

export interface TreeOption {
  id: string;
  label: string;
  children?: TreeOption[];
  [key: string]: unknown;
}

const props = defineProps({
  modalId: { type: String, default: 'review-modal' },
  loading: { type: Boolean, default: false },
  /** The row could not be loaded: the form is replaced by a message. */
  loadFailed: { type: Boolean, default: false },
  /** True while the save runs: the modal cannot be submitted again or closed. */
  saving: { type: Boolean, default: false },
  /** Unsaved text of an earlier session. */
  draft: { type: Object as PropType<EditorDraft | null>, default: null },
  reviewInfo: { type: Object as PropType<ReviewInfoShape>, required: true },
  entityInfo: { type: Object as PropType<EntityInfoShape>, required: true },
  phenotypeOptions: { type: Array as PropType<TreeOption[]>, default: () => [] },
  variationOptions: { type: Array as PropType<TreeOption[]>, default: () => [] },
  /** #612: forwarded straight through to ReviewEditForm. */
  variationZones: {
    type: Object as PropType<VariationProvenanceZonesApi | null>,
    default: null,
  },
  selectPhenotype: { type: Array as PropType<string[]>, default: () => [] },
  selectVariation: { type: Array as PropType<string[]>, default: () => [] },
  selectAdditionalReferences: { type: Array as PropType<string[]>, default: () => [] },
  selectGeneReviews: { type: Array as PropType<string[]>, default: () => [] },
  userIcon: {
    type: Object as PropType<Record<string, string>>,
    default: () => ({}),
  },
  tagValidator: { type: Function as PropType<(tag: string) => boolean>, required: true },
});

const emit = defineEmits<{
  (e: 'ok'): void;
  (e: 'hide', event: ModalHideEvent): void;
  (e: 'update:reviewInfo', value: ReviewInfoShape): void;
  (e: 'update:selectPhenotype', value: string[]): void;
  (e: 'update:selectVariation', value: string[]): void;
  (e: 'update:selectAdditionalReferences', value: string[]): void;
  (e: 'update:selectGeneReviews', value: string[]): void;
}>();

// See EditStatusModal for rationale; parent calls `.show()`/`.hide()` through
// the wrapper's template ref.
/**
 * Forwards only a hide that would really close the modal. A click on Save also
 * ends in a `hide` (trigger "ok"), but the parent closes the modal itself once
 * the save has succeeded.
 */
function onHide(event: ModalHideEvent): void {
  holdOpenWhile(props.saving, event);
  if (props.saving || event.trigger === 'ok') return;
  emit('hide', event);
}

const modalRef = ref<{ show?: () => void; hide?: () => void } | null>(null);
defineExpose({
  show: (): void => modalRef.value?.show?.(),
  hide: (): void => modalRef.value?.hide?.(),
});
</script>
