// views/curate/composables/useEntityHeader.ts
/**
 * The entity badges at the top of an approval page's edit modal.
 *
 * They belong to one opened row: the previous entity is cleared before the next
 * one loads, and a slow answer for an earlier row is dropped. Otherwise a
 * curator could edit one entity under the name of another.
 */

import { ref } from 'vue';
import type { AxiosInstance } from 'axios';
import type { EntityInfoShape } from '@/components/review/EditReviewModal.vue';
import { fetchEntity } from '@/composables/review/useReviewApprovalActions';
import { createFormLoadOwner } from './formLoadOwnership';

const emptyEntity = (): EntityInfoShape => ({
  entity_id: 0,
  symbol: '',
  hgnc_id: '',
  disease_ontology_id_version: '',
  disease_ontology_name: '',
  hpo_mode_of_inheritance_term_name: '',
  hpo_mode_of_inheritance_term: '',
});

export function useEntityHeader(getAxios: () => AxiosInstance, onError: (e: unknown) => void) {
  const entity_info = ref<EntityInfoShape>(emptyEntity());
  const owner = createFormLoadOwner();

  function reset(): void {
    owner.cancel();
    entity_info.value = emptyEntity();
  }

  async function load(entityId: number): Promise<void> {
    reset();
    const request = owner.begin();
    try {
      const row = await fetchEntity(getAxios(), entityId);
      if (request.isCurrent() && row) entity_info.value = row as EntityInfoShape;
    } catch (e) {
      if (request.isCurrent()) onError(e);
    } finally {
      owner.finish(request);
    }
  }

  return { entity_info, load, reset };
}

export default useEntityHeader;
