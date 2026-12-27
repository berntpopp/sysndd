<!-- components/llm/LlmConfigPanel.vue -->
<template>
  <BCard>
    <template #header>
      <h6 class="mb-0">Model Configuration</h6>
    </template>

    <BAlert v-if="!config?.gemini_configured" variant="warning" :model-value="true">
      <strong>Gemini API not configured.</strong>
      Set the <code>GEMINI_API_KEY</code> environment variable to enable LLM features.
    </BAlert>

    <BAlert v-if="invalidModelMessage" variant="danger" :model-value="true">
      <strong>Current Gemini model is invalid.</strong>
      {{ invalidModelMessage }}
    </BAlert>

    <BAlert v-if="ignoredSelectionMessage" variant="warning" :model-value="true">
      <strong>The selected model is not used.</strong>
      {{ ignoredSelectionMessage }}
    </BAlert>

    <BAlert v-if="operatorAllowedMessage" variant="warning" :model-value="true">
      <strong>Operator-allowlisted Gemini model.</strong>
      {{ operatorAllowedMessage }}
    </BAlert>

    <BForm @submit.prevent>
      <BFormGroup label="Current Model" label-for="model-select">
        <BFormSelect
          id="model-select"
          v-model="selectedModel"
          :options="modelOptions"
          :disabled="modelSelectDisabled"
          @change="handleModelChange"
        />
        <BFormText v-if="selectedModelInfo">
          {{ selectedModelInfo.description }}
          <br />
          <small class="text-muted">
            Rate limit: {{ selectedModelInfo.rpm_limit?.toLocaleString() ?? 'N/A' }} RPM
            <span
              v-if="
                typeof selectedModelInfo.rpd_limit === 'number' && selectedModelInfo.rpd_limit > 0
              "
            >
              , {{ selectedModelInfo.rpd_limit.toLocaleString() }} RPD
            </span>
          </small>
        </BFormText>
        <div class="d-flex flex-wrap align-items-center gap-2 mt-2">
          <small class="text-muted">{{ sourceMessage }}</small>
          <BButton
            v-if="storedModel"
            variant="outline-secondary"
            size="sm"
            data-testid="llm-reset-model"
            :disabled="loading"
            @click="emit('reset-model')"
          >
            Reset to server default
          </BButton>
        </div>
      </BFormGroup>

      <BFormGroup label="Rate Limiting" class="mt-4">
        <BRow>
          <BCol md="6">
            <BFormGroup label="Capacity (requests)" label-size="sm">
              <BFormInput
                :model-value="config?.rate_limit?.capacity"
                type="number"
                disabled
                size="sm"
              />
            </BFormGroup>
          </BCol>
          <BCol md="6">
            <BFormGroup label="Window (seconds)" label-size="sm">
              <BFormInput
                :model-value="config?.rate_limit?.fill_time_s"
                type="number"
                disabled
                size="sm"
              />
            </BFormGroup>
          </BCol>
        </BRow>
        <BFormText>
          Rate limiting is configured in the API. Edit
          <code>llm-service.R</code> to change.
        </BFormText>
      </BFormGroup>

      <BFormGroup label="Additional Settings" class="mt-4">
        <BRow>
          <BCol md="6">
            <BFormGroup label="Backoff Base (seconds)" label-size="sm">
              <BFormInput
                :model-value="config?.rate_limit?.backoff_base"
                type="number"
                disabled
                size="sm"
              />
            </BFormGroup>
          </BCol>
          <BCol md="6">
            <BFormGroup label="Max Retries" label-size="sm">
              <BFormInput
                :model-value="config?.rate_limit?.max_retries"
                type="number"
                disabled
                size="sm"
              />
            </BFormGroup>
          </BCol>
        </BRow>
      </BFormGroup>
    </BForm>
  </BCard>
</template>

<script setup lang="ts">
import { ref, computed, watch } from 'vue';
import {
  BCard,
  BAlert,
  BButton,
  BForm,
  BFormGroup,
  BFormSelect,
  BFormText,
  BFormInput,
  BRow,
  BCol,
} from 'bootstrap-vue-next';
import type { LlmConfig } from '@/types/llm';

const props = defineProps<{
  config: LlmConfig | null;
  loading: boolean;
}>();

const emit = defineEmits<{
  (e: 'update-model', model: string): void;
  (e: 'reset-model'): void;
}>();

const selectedModel = ref(props.config?.current_model || '');

watch(
  () => props.config?.current_model,
  (newVal) => {
    if (newVal) selectedModel.value = newVal;
  }
);

const modelOptions = computed(
  () =>
    props.config?.available_models?.map((m) => ({
      value: m.model_id,
      text: `${m.display_name} - ${m.recommended_for}`,
    })) ?? []
);

const selectedModelInfo = computed(() =>
  props.config?.available_models?.find((m) => m.model_id === selectedModel.value)
);

const modelSelectDisabled = computed(() => props.loading || !props.config?.gemini_configured);

const invalidModelMessage = computed(() => {
  if (!props.config || props.config.valid) return '';
  return props.config.warning || `${props.config.current_model} is not allowed.`;
});

// The API sends a missing value as {} or null.
const storedModel = computed(() => {
  const model: unknown = props.config?.selected_model;
  return typeof model === 'string' ? model : '';
});

// The stored model was withdrawn; the API names it and the one it uses instead.
const ignoredSelectionMessage = computed(() => {
  if (!props.config?.valid || !storedModel.value) return '';
  if (props.config.source === 'admin') return '';
  return props.config.warning || `${storedModel.value} is no longer available.`;
});

const sourceMessage = computed(() => {
  switch (props.config?.source) {
    case 'admin':
      return 'Selected on this page.';
    case 'env':
      return 'Set by the GEMINI_MODEL environment variable.';
    case 'config':
      return 'Set by the server configuration.';
    default:
      return 'Built-in default.';
  }
});

const operatorAllowedMessage = computed(() => {
  if (!props.config?.operator_allowed || !props.config.valid) return '';
  if (ignoredSelectionMessage.value) return '';
  return props.config.warning || `${props.config.current_model} is allowed by operator override.`;
});

function handleModelChange() {
  if (modelSelectDisabled.value) return;
  emit('update-model', selectedModel.value);
}
</script>
