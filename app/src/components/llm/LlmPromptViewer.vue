<!-- components/llm/LlmPromptViewer.vue -->
<!-- Read-only: prompts are part of the API code, see llm-prompt-examples.R. -->
<template>
  <BCard>
    <template #header>
      <BRow class="align-items-center">
        <BCol>
          <h6 class="mb-0">Prompts</h6>
        </BCol>
        <BCol class="text-end">
          <BFormSelect
            v-model="selectedPrompt"
            :options="promptOptions"
            size="sm"
            class="w-auto"
            aria-label="Prompt to show"
          />
        </BCol>
      </BRow>
    </template>

    <div v-if="currentPrompt">
      <p v-if="currentPrompt.description" class="small text-muted">
        {{ currentPrompt.description }}
      </p>
      <BFormGroup
        :label="`${promptLabels[selectedPrompt]} prompt (version ${currentPrompt.version})`"
        label-for="llm-prompt-text"
      >
        <BFormTextarea
          id="llm-prompt-text"
          :model-value="currentPrompt.template_text"
          rows="20"
          class="font-monospace"
          style="font-size: 0.85rem; line-height: 1.4"
          readonly
        />
      </BFormGroup>
    </div>

    <BAlert v-else variant="info" :model-value="true">
      No prompts loaded. Click Refresh to load them.
    </BAlert>
  </BCard>
</template>

<script setup lang="ts">
import { ref, computed } from 'vue';
import type { PromptTemplates, PromptType } from '@/types/llm';

const props = defineProps<{
  prompts: PromptTemplates | null;
}>();

const selectedPrompt = ref<PromptType>('functional_generation');

const promptOptions = [
  { value: 'functional_generation', text: 'Functional - Generation' },
  { value: 'functional_judge', text: 'Functional - Judge' },
  { value: 'phenotype_generation', text: 'Phenotype - Generation' },
  { value: 'phenotype_judge', text: 'Phenotype - Judge' },
];

const promptLabels: Record<PromptType, string> = {
  functional_generation: 'Functional cluster generation',
  functional_judge: 'Functional cluster validation',
  phenotype_generation: 'Phenotype cluster generation',
  phenotype_judge: 'Phenotype cluster validation',
};

const currentPrompt = computed(() => props.prompts?.[selectedPrompt.value]);
</script>
