<!-- views/curate/components/DraftRestoreNotice.vue -->
<!-- Offers the text that was kept when the session ended (`useEditorDraft`). -->
<template>
  <BAlert
    v-if="draft?.offer"
    :model-value="true"
    variant="warning"
    class="draft-restore-notice"
    data-testid="draft-restore-notice"
  >
    <p class="mb-1">
      Unsaved changes to this {{ label }} were kept when you were signed out
      {{ draft.offer.savedAt }}. Restoring them replaces what is in the form.
    </p>
    <p v-if="draft.offer.changed" class="mb-1 fw-semibold" data-testid="draft-restore-changed">
      The {{ label }} on the server has changed since then. Check the restored text before you save,
      so that it does not undo the newer version.
    </p>
    <div class="d-flex gap-2 mt-2">
      <BButton size="sm" variant="primary" :disabled="disabled" @click="draft.restore()">
        Restore my changes
      </BButton>
      <BButton size="sm" variant="outline-secondary" :disabled="disabled" @click="draft.discard()">
        Discard them
      </BButton>
    </div>
  </BAlert>
</template>

<script setup lang="ts">
import type { EditorDraft } from '../composables/useEditorDraft';

defineProps<{ draft?: EditorDraft | null; label: 'review' | 'status'; disabled?: boolean }>();
</script>
