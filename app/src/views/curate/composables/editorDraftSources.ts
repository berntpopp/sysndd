// views/curate/composables/editorDraftSources.ts
/**
 * How `useEditorDraft` reads and writes each kind of curation form. All review
 * forms map to the same fields, and so do all status forms, whatever shape the
 * form keeps them in.
 */

import type { Ref } from 'vue';
import type { ReviewDraftFields, StatusDraftFields } from './useEditorDraft';
import type useReviewForm from './useReviewForm';
import type useStatusForm from './useStatusForm';

interface Dirty {
  readonly value: boolean;
}

/** Forms that keep the review in separate refs (approval and modify pages). */
export function reviewRefsDraftSource(refs: {
  info: Ref<{ synopsis?: string | null; comment?: string | null }>;
  phenotypes: Ref<string[]>;
  variationOntology: Ref<string[]>;
  variationConfirmed: Ref<string[]>;
  publications: Ref<string[]>;
  genereviews: Ref<string[]>;
}) {
  const { info, phenotypes, variationOntology, variationConfirmed } = refs;
  return {
    kind: 'review' as const,
    read: (): ReviewDraftFields => ({
      synopsis: info.value.synopsis ?? '',
      comment: info.value.comment ?? '',
      phenotypes: [...phenotypes.value],
      variationOntology: [...variationOntology.value],
      variationConfirmed: [...variationConfirmed.value],
      publications: [...refs.publications.value],
      genereviews: [...refs.genereviews.value],
    }),
    write: (fields: ReviewDraftFields, context?: { changed: boolean }): void => {
      info.value = { ...info.value, synopsis: fields.synopsis, comment: fields.comment };
      phenotypes.value = [...fields.phenotypes];
      variationOntology.value = [...fields.variationOntology];
      // #608: never re-arm confirmations when the server record changed underneath the draft.
      variationConfirmed.value = context?.changed ? [] : [...fields.variationConfirmed];
      refs.publications.value = [...fields.publications];
      refs.genereviews.value = [...fields.genereviews];
    },
  };
}

export function reviewFormDraftSource(form: ReturnType<typeof useReviewForm>) {
  const { formData } = form;
  return {
    kind: 'review' as const,
    read: (): ReviewDraftFields => ({
      synopsis: formData.synopsis ?? '',
      comment: formData.comment ?? '',
      phenotypes: [...formData.phenotypes],
      variationOntology: [...formData.variationOntology],
      variationConfirmed: [...formData.variationConfirmed],
      publications: [...formData.publications],
      genereviews: [...formData.genereviews],
    }),
    write: (fields: ReviewDraftFields, context?: { changed: boolean }): void => {
      formData.synopsis = fields.synopsis;
      formData.comment = fields.comment;
      formData.phenotypes = [...fields.phenotypes];
      formData.variationOntology = [...fields.variationOntology];
      // #608: never re-arm confirmations when the server record changed underneath the draft.
      formData.variationConfirmed = context?.changed ? [] : [...fields.variationConfirmed];
      formData.publications = [...fields.publications];
      formData.genereviews = [...fields.genereviews];
    },
    isDirty: () => form.hasChanges.value,
  };
}

const readStatus = (source: {
  category_id?: number | null;
  comment?: string | null;
  problematic?: unknown;
}): StatusDraftFields => ({
  category_id: source.category_id ?? null,
  comment: source.comment ?? '',
  problematic: Boolean(source.problematic),
});

export function statusFormDraftSource(form: ReturnType<typeof useStatusForm>) {
  return {
    kind: 'status' as const,
    read: () => readStatus(form.formData),
    write: (fields: StatusDraftFields): void => {
      Object.assign(form.formData, fields);
    },
    isDirty: () => form.hasChanges.value,
  };
}

/** Forms that keep the whole status row in one ref (approval pages). */
export function statusInfoDraftSource<Info extends Parameters<typeof readStatus>[0]>(
  info: Ref<Info>,
  hasChanges: Dirty
) {
  return {
    kind: 'status' as const,
    read: () => readStatus(info.value),
    write: (fields: StatusDraftFields): void => {
      info.value = { ...info.value, ...fields };
    },
    isDirty: () => hasChanges.value,
  };
}
