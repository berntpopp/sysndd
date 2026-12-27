import type { EffectType, PathogenicityClass } from '@/types/protein';
import { normalizeEffectType, pathogenicitySeverityRank } from '@/types/protein';
import { normalizeConditionList } from './proteinLollipopControls';

export interface GeneStructureVariantLike {
  genomicPosition: number;
  classification: PathogenicityClass;
  majorConsequence?: string | null;
  conditions?: string[];
}

export interface AggregatedGeneStructureVariant<T extends GeneStructureVariantLike> {
  /** Mean position of the variants in the bin: where the marker is drawn */
  genomicPosition: number;
  /** Lowest and highest position in the bin */
  positionRange: [number, number];
  count: number;
  /** Most severe class in the bin, as in the protein plot */
  dominantClassification: PathogenicityClass;
  /** Most frequent effect type in the bin */
  dominantEffect: EffectType;
  classifications: Partial<Record<PathogenicityClass, number>>;
  variants: T[];
}

export interface GeneStructureVariantFilterState {
  pathogenicity: Record<string, boolean>;
  effectFilters: Record<EffectType, boolean>;
  selectedConditions?: string[] | null;
}

const AGGREGATION_THRESHOLD = 500;
const MIN_MARKER_RADIUS = 3;
const MAX_MARKER_RADIUS = 12;
const MIN_OPACITY = 0.25;
const MAX_OPACITY = 0.95;
const DENSITY_THRESHOLD = 200;

export function aggregateVariantsByGenomicPosition<T extends GeneStructureVariantLike>(
  variants: T[],
  geneLength: number
): AggregatedGeneStructureVariant<T>[] {
  const binSize = Math.max(100, Math.floor(geneLength / 100));
  const binMap = new Map<number, T[]>();

  for (const variant of variants) {
    const binKey = Math.floor(variant.genomicPosition / binSize) * binSize;
    if (!binMap.has(binKey)) {
      binMap.set(binKey, []);
    }
    binMap.get(binKey)!.push(variant);
  }

  return Array.from(binMap.values()).map((binVariants) => {
    const classifications: Partial<Record<PathogenicityClass, number>> = {};
    const effects = new Map<EffectType, number>();
    let dominantClassification = binVariants[0].classification;
    let positionSum = 0;
    let first = Infinity;
    let last = -Infinity;

    for (const variant of binVariants) {
      const { classification, genomicPosition } = variant;
      classifications[classification] = (classifications[classification] ?? 0) + 1;
      if (
        pathogenicitySeverityRank(classification) >
        pathogenicitySeverityRank(dominantClassification)
      ) {
        dominantClassification = classification;
      }

      const effect = normalizeEffectType(variant.majorConsequence ?? '');
      effects.set(effect, (effects.get(effect) ?? 0) + 1);

      positionSum += genomicPosition;
      first = Math.min(first, genomicPosition);
      last = Math.max(last, genomicPosition);
    }

    const [dominantEffect] = [...effects].reduce((a, b) => (b[1] > a[1] ? b : a));

    return {
      genomicPosition: Math.round(positionSum / binVariants.length),
      positionRange: [first, last],
      count: binVariants.length,
      dominantClassification,
      dominantEffect,
      classifications,
      variants: binVariants,
    };
  });
}

export function calculateAggregatedRadius(count: number, maxCount: number): number {
  const scale = Math.sqrt(count / Math.max(maxCount, 1));
  return MIN_MARKER_RADIUS + scale * (MAX_MARKER_RADIUS - MIN_MARKER_RADIUS);
}

export function calculateDynamicOpacity(visibleCount: number): number {
  const densityFactor = Math.min(1, DENSITY_THRESHOLD / Math.max(visibleCount, 1));
  const opacity = 0.4 + 0.6 * densityFactor;
  return Math.max(MIN_OPACITY, Math.min(MAX_OPACITY, opacity));
}

export function determineRenderingMode(visibleCount: number): 'aggregated' | 'individual' {
  return visibleCount > AGGREGATION_THRESHOLD ? 'aggregated' : 'individual';
}

export function isGeneStructureVariantVisible(
  variant: GeneStructureVariantLike,
  filterState: GeneStructureVariantFilterState
): boolean {
  const pathogenicityVisible = filterState.pathogenicity[variant.classification] ?? true;
  const effectType = normalizeEffectType(variant.majorConsequence ?? '');
  const effectVisible = filterState.effectFilters[effectType];

  let conditionVisible = true;
  if (filterState.selectedConditions && filterState.selectedConditions.length > 0) {
    const conds = normalizeConditionList(variant.conditions);
    conditionVisible = conds.some((c) => filterState.selectedConditions!.includes(c));
  }

  return pathogenicityVisible && effectVisible && conditionVisible;
}

/**
 * Calculates adaptive vertical step size between stacked variant lollipops
 * ensuring that dense clusters never exceed the available headroom.
 */
export function calculateDynamicStemStep(
  maxAllowedStemHeight: number,
  baseStemHeight: number,
  stackCount: number,
  maxStep: number = 8
): number {
  if (stackCount <= 1) return 0;
  return Math.min(maxStep, Math.max(0, (maxAllowedStemHeight - baseStemHeight) / (stackCount - 1)));
}

/**
 * Calculates safe stem height for an individual variant marker at a given stack index,
 * strictly bounded by the maximum allowed headroom.
 */
export function calculateSafeStemHeight(
  stackIndex: number,
  stackCount: number,
  baseStemHeight: number,
  maxAllowedStemHeight: number,
  maxStep: number = 8
): number {
  const effectiveCount = Math.max(1, stackCount);
  const clampedIndex = Math.min(Math.max(0, stackIndex), effectiveCount - 1);
  const step = calculateDynamicStemStep(
    maxAllowedStemHeight,
    baseStemHeight,
    effectiveCount,
    maxStep
  );
  return baseStemHeight + clampedIndex * step;
}
