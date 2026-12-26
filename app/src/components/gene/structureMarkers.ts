/**
 * structureMarkers.ts
 *
 * Decides which residue markers the 3D viewer shows for the ticked variants.
 * Several variants can sit on one residue but the viewer has room for one sphere
 * there, so the sphere takes the most severe variant that is currently visible.
 */

import type { ClinVarVariant } from '@/types/external';
import {
  ACMG_COLORS,
  classifyClinicalSignificance,
  parseResidueNumber,
  type AcmgClassification,
} from '@/types/alphafold';
import { normalizeClassification, pathogenicitySeverityRank } from '@/types/protein';

export interface StructureMarker {
  color: string;
  label: string;
}

/** Colour for ClinVar terms outside the ACMG tiers (e.g. "drug response"). */
export const UNCLASSIFIED_MARKER_COLOR = '#999999';

/** One marker per residue for the selected variants whose class is not hidden. */
export function buildStructureMarkers(
  selected: Iterable<ClinVarVariant>,
  hidden: readonly AcmgClassification[]
): Map<number, StructureMarker> {
  const best = new Map<number, { rank: number; marker: StructureMarker }>();

  for (const variant of selected) {
    const residue = parseResidueNumber(variant.hgvsp);
    if (residue === null) continue;
    const classification = classifyClinicalSignificance(variant.clinical_significance);
    if (classification !== null && hidden.includes(classification)) continue;

    const rank = pathogenicitySeverityRank(normalizeClassification(variant.clinical_significance));
    const current = best.get(residue);
    if (current && current.rank >= rank) continue;
    best.set(residue, {
      rank,
      marker: {
        color: classification ? ACMG_COLORS[classification] : UNCLASSIFIED_MARKER_COLOR,
        label: variant.hgvsp || variant.variant_id,
      },
    });
  }

  return new Map([...best].map(([residue, { marker }]) => [residue, marker]));
}
