// app/src/views/curate/composables/useEntityMutations.ts
import { ref } from 'vue';
import { apiClient } from '@/api/client';
import { extractApiErrorMessage } from '@/utils/api-errors';
import { splitOntologyTag } from '@/utils/ontologyTags';

import Submission from '@/assets/js/classes/submission/submissionSubmission';
import Phenotype from '@/assets/js/classes/submission/submissionPhenotype';
import Variation from '@/assets/js/classes/submission/submissionVariation';
import Literature from '@/assets/js/classes/submission/submissionLiterature';

const apiBase = import.meta.env.VITE_API_URL ?? '';

export type SubmittingState = 'rename' | 'deactivate' | 'review' | 'status' | 'combined' | null;

export interface UseEntityMutationsOptions {
  onToast?: (...args: unknown[]) => void;
  onAnnounce?: (msg: string, politeness?: 'polite' | 'assertive') => void;
}

export interface RenameArgs {
  entity_info: any;
  ontology_input: string | null;
}

export interface DeactivateArgs {
  entity_info: any;
  deactivate_check: boolean;
  replace_entity_input: number | null;
}

export interface SubmitReviewArgs {
  review_info: any;
  select_phenotype: string[];
  select_variation: string[];
  /**
   * #612: per-tag provenance action from `useVariationProvenanceZones`.
   *
   * Optional so every existing caller is unchanged. The value is OMITTED, never
   * set to null, when there is no action — so a submission from a surface with
   * no zone picker serialises byte-identically to its pre-#608 self and the
   * server sees only an explicit curator decision.
   */
  provenance_action_for?: (tag: string) => 'confirm' | undefined;
  select_additional_references: string[];
  select_gene_reviews: string[];
  /**
   * Curator+ only. Forwarded to the API as `?direct_approval=true` so the
   * freshly created review is approved in the same request. The server
   * re-checks the role; a non-Curator flag is rejected with 403.
   */
  direct_approval?: boolean;
}

export function useEntityMutations(options: UseEntityMutationsOptions = {}) {
  const { onToast, onAnnounce } = options;
  const submitting = ref<SubmittingState>(null);

  async function rename(args: RenameArgs): Promise<void> {
    submitting.value = 'rename';
    // Build the wire payload from a clone so a failed request doesn't
    // leave the caller's reactive entity_info with the new ontology id.
    const renamed = { ...args.entity_info, disease_ontology_id_version: args.ontology_input };
    const submission = new Submission(renamed);
    try {
      const response = await apiClient.raw.post(`${apiBase}/api/entity/rename`, {
        rename_json: submission,
      });
      // Persist successful change back to the caller's entity_info.
      args.entity_info.disease_ontology_id_version = args.ontology_input;
      onToast?.(
        `The new disease name for this entity has been submitted (status ${response.status} (${response.statusText})).`,
        'Success',
        'success'
      );
      onAnnounce?.('Disease name updated successfully');
    } catch (e) {
      const msg = extractApiErrorMessage(e, 'Failed to update disease name');
      onToast?.(msg, 'Error', 'danger');
      onAnnounce?.('Failed to update disease name', 'assertive');
      throw e;
    } finally {
      submitting.value = null;
    }
  }

  async function deactivate(args: DeactivateArgs): Promise<void> {
    submitting.value = 'deactivate';
    const nextActive = args.deactivate_check ? 0 : 1;
    const nextReplacedBy = args.replace_entity_input === null ? null : args.replace_entity_input;
    // Build the wire payload from a clone so a failed request doesn't
    // leave the caller's reactive entity_info with mutated is_active/replaced_by.
    const deactivated = {
      ...args.entity_info,
      is_active: nextActive,
      replaced_by: nextReplacedBy,
    };
    const submission = new Submission(deactivated);
    try {
      const response = await apiClient.raw.post(`${apiBase}/api/entity/deactivate`, {
        deactivate_json: submission,
      });
      // Persist successful change back to the caller's entity_info.
      args.entity_info.is_active = nextActive;
      args.entity_info.replaced_by = nextReplacedBy;
      onToast?.(
        `The deactivation for this entity has been submitted (status ${response.status} (${response.statusText})).`,
        'Success',
        'success'
      );
      onAnnounce?.('Entity deactivation submitted successfully');
    } catch (e) {
      const msg = extractApiErrorMessage(e, 'Failed to deactivate entity');
      onToast?.(msg, 'Error', 'danger');
      onAnnounce?.('Failed to deactivate entity', 'assertive');
      throw e;
    } finally {
      submitting.value = null;
    }
  }

  /**
   * Creates the review row. Leaves `submitting` and all messages to the caller,
   * so the combined status-and-review flow can report both parts itself.
   */
  async function postReview(args: SubmitReviewArgs) {
    const additional_clean = args.select_additional_references.map((s) => s.replace(/\s+/g, ''));
    const gene_reviews_clean = args.select_gene_reviews.map((s) => s.replace(/\s+/g, ''));

    // The curation tag is "<modifier_id>-<ontology_CURIE>", and the CURIE half
    // may itself contain a hyphen. `split('-')[1]` returned only the segment
    // between the first two hyphens, silently submitting a truncated id (#611);
    // splitOntologyTag() splits on the FIRST separator only.
    // The payload is a copy: a failed request must leave the form as it was.
    const review_json = {
      ...args.review_info,
      literature: new Literature(additional_clean, gene_reviews_clean),
      phenotypes: args.select_phenotype.map((item) => {
        const { modifierId, ontologyId } = splitOntologyTag(item);
        return new Phenotype(ontologyId, modifierId);
      }),
      variation_ontology: args.select_variation.map((item) => {
        const { modifierId, ontologyId } = splitOntologyTag(item);
        return new Variation(ontologyId, modifierId, args.provenance_action_for?.(item));
      }),
    };

    // direct_approval is appended as a query param so the wire shape stays
    // `POST /api/review/create` (the spec pins this path). The server
    // re-validates Curator role before approving — the flag is never trusted
    // on its own.
    return apiClient.raw.post(
      `${apiBase}/api/review/create`,
      { review_json },
      args.direct_approval ? { params: { direct_approval: true } } : undefined
    );
  }

  async function submitReview(args: SubmitReviewArgs): Promise<void> {
    submitting.value = 'review';
    try {
      const response = await postReview(args);
      onToast?.(
        `The new review for this entity has been submitted (status ${response.status} (${response.statusText})).`,
        'Success',
        'success'
      );
      onAnnounce?.('Review submitted successfully');
    } catch (e) {
      const msg = extractApiErrorMessage(e, 'Failed to submit review');
      onToast?.(msg, 'Error', 'danger');
      onAnnounce?.('Failed to submit review', 'assertive');
      throw e;
    } finally {
      submitting.value = null;
    }
  }

  function setSubmittingState(state: SubmittingState): void {
    submitting.value = state;
  }

  return { submitting, rename, deactivate, postReview, submitReview, setSubmittingState };
}
