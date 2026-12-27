<!-- src/components/gene/VariantTooltip.vue -->
<!--
  Tooltip component for displaying ClinVar variant details.

  Uses structured data instead of v-html to avoid XSS vulnerabilities.
  Holds its own hover state (show/hide are exposed), so hovering a row re-renders
  this tooltip only and not the parent's list of up to several thousand variants.
  Renders variant notation, classification, and review status.

  Pattern inspired by hnf1b-db TimelineTooltip component.
-->
<template>
  <!-- Teleport to body to avoid positioning issues inside scrollable containers -->
  <Teleport to="body">
    <div v-if="data" class="variant-tooltip" :style="tooltipStyle">
      <!-- Variant notation (primary identifier) -->
      <div class="tooltip-header">
        <strong>{{ data.hgvsp || data.variantId }}</strong>
      </div>

      <!-- Coding notation (if different from protein) -->
      <div v-if="data.hgvsc" class="tooltip-row coding-notation">
        {{ data.hgvsc }}
      </div>

      <!-- Classification with colored dot -->
      <div class="tooltip-row classification-row">
        <span class="classification-dot" :style="{ backgroundColor: data.color }" />
        <span>{{ data.label }}</span>
      </div>

      <!-- ClinVar review stars -->
      <div class="tooltip-row review-row">
        <span class="review-stars">{{ reviewStars }}</span>
        <span class="review-text">ClinVar review</span>
      </div>

      <!-- ClinVar reported condition(s) -->
      <div v-if="data.conditions && data.conditions.length > 0" class="tooltip-row condition-row">
        <span class="condition-label">Condition:</span>
        <span class="condition-text" :title="data.conditions.join(', ')">
          {{ formattedConditions }}
        </span>
      </div>
    </div>
  </Teleport>
</template>

<script setup lang="ts">
import { computed, ref, type CSSProperties } from 'vue';

/**
 * Tooltip data structure for variant display
 */
export interface VariantTooltipData {
  /** HGVS protein notation (e.g., "p.Arg123Trp") */
  hgvsp: string | null;
  /** HGVS coding notation (e.g., "c.456A>G") */
  hgvsc: string | null;
  /** Variant ID fallback */
  variantId: string;
  /** ACMG classification label */
  label: string;
  /** ACMG classification color (hex) */
  color: string;
  /** ClinVar gold stars (0-4) */
  goldStars: number;
  /** ClinVar reported disease conditions */
  conditions?: string[];
}

interface TooltipPosition {
  top: number;
  left: number;
}

const data = ref<VariantTooltipData | null>(null);
const position = ref<TooltipPosition>({ top: 0, left: 0 });

function show(next: VariantTooltipData, at: TooltipPosition): void {
  data.value = next;
  position.value = at;
}

function hide(): void {
  data.value = null;
}

defineExpose({ show, hide });

/**
 * Computed style for tooltip positioning
 */
const tooltipStyle = computed<CSSProperties>(() => ({
  top: `${position.value.top}px`,
  left: `${position.value.left}px`,
}));

/**
 * Generate star display for ClinVar review status
 */
const reviewStars = computed(() => {
  const stars = data.value?.goldStars ?? 0;
  return '★'.repeat(stars) + '☆'.repeat(4 - stars);
});

/**
 * Format conditions for compact tooltip display
 */
const formattedConditions = computed(() => {
  const list = data.value?.conditions;
  if (!list || list.length === 0) return '';
  if (list.length <= 2) return list.join(', ');
  return `${list.slice(0, 2).join(', ')} (+${list.length - 2} more)`;
});
</script>

<!-- Note: Not scoped because Teleport renders outside component tree -->
<style>
.variant-tooltip {
  position: fixed;
  background: rgba(0, 0, 0, 0.85);
  color: #fff;
  border-radius: 4px;
  padding: 8px 12px;
  font-size: 12px;
  line-height: 1.4;
  white-space: nowrap;
  box-shadow: 0 2px 8px rgba(0, 0, 0, 0.2);
  z-index: 9999;
  pointer-events: none;
  transition:
    opacity 0.15s,
    visibility 0.15s;
  text-align: left;
}

/* Tooltip arrow pointing right (towards the item) */
.variant-tooltip::after {
  content: '';
  position: absolute;
  right: -6px;
  top: 50%;
  transform: translateY(-50%);
  border-width: 6px;
  border-style: solid;
  border-color: transparent transparent transparent rgba(0, 0, 0, 0.85);
}

.variant-tooltip .tooltip-header {
  margin-bottom: 4px;
}

.variant-tooltip .tooltip-row {
  margin-bottom: 2px;
}

.variant-tooltip .coding-notation {
  color: #adb5bd;
  font-size: 11px;
}

.variant-tooltip .classification-row {
  display: flex;
  align-items: center;
  gap: 4px;
}

.variant-tooltip .classification-dot {
  display: inline-block;
  width: 8px;
  height: 8px;
  border-radius: 50%;
  flex-shrink: 0;
}

.variant-tooltip .review-row {
  display: flex;
  align-items: center;
  gap: 4px;
}

.variant-tooltip .review-stars {
  color: #ffc107;
}

.variant-tooltip .review-text {
  color: #adb5bd;
  font-size: 11px;
}

.variant-tooltip .condition-row {
  display: flex;
  align-items: center;
  gap: 4px;
  max-width: 320px;
}

.variant-tooltip .condition-label {
  color: #adb5bd;
  font-size: 11px;
  flex-shrink: 0;
}

.variant-tooltip .condition-text {
  color: #90caf9;
  font-size: 11px;
  overflow: hidden;
  text-overflow: ellipsis;
  white-space: nowrap;
}
</style>
