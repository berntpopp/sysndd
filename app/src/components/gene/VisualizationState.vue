<!-- src/components/gene/VisualizationState.vue -->
<!--
  What a visualization tab shows instead of its plot: the provider has no data for
  this gene (icon + message), or it could not be reached (message + Retry). The two
  must look different, because "no variants" is a finding and an outage is not.
  `inline` is the one-line form for a plot that is missing one of its sources.
-->
<template>
  <div
    class="visualization-state"
    :class="{ 'visualization-state--inline': inline }"
    :role="failed ? 'alert' : undefined"
  >
    <i :class="failed ? 'bi bi-exclamation-triangle' : icon" aria-hidden="true" />
    <p>{{ message }}</p>
    <BButton
      v-if="failed"
      :class="inline ? 'py-0' : 'mt-2'"
      variant="outline-primary"
      size="sm"
      @click="$emit('retry')"
    >
      Retry
    </BButton>
  </div>
</template>

<script setup lang="ts">
import { BButton } from 'bootstrap-vue-next';

withDefaults(
  defineProps<{
    message: string;
    /** Icon classes for the "no data" state */
    icon?: string;
    /** The provider could not be reached: warn and offer a retry */
    failed?: boolean;
    inline?: boolean;
  }>(),
  { icon: 'bi bi-info-circle', failed: false, inline: false }
);

defineEmits<{ (e: 'retry'): void }>();
</script>

<style scoped>
.visualization-state {
  display: flex;
  flex-direction: column;
  align-items: center;
  justify-content: center;
  min-height: 200px;
  color: #6c757d;
  text-align: center;
}

.visualization-state > i {
  font-size: 2.5rem;
  margin-bottom: 12px;
  opacity: 0.5;
}

.visualization-state p {
  margin: 0;
  font-size: 0.95rem;
}

.visualization-state--inline {
  flex-direction: row;
  flex-wrap: wrap;
  gap: 8px;
  min-height: 0;
  padding: 4px 8px;
}

.visualization-state--inline > i {
  font-size: 1rem;
  margin: 0;
}

.visualization-state--inline p {
  font-size: 0.8rem;
}
</style>
