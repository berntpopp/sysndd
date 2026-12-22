// composables/plddtColorScheme.ts

import * as NGL from 'ngl';
import { PLDDT_LEGEND } from '@/types/alphafold';

/**
 * AlphaFold confidence colour for one pLDDT score, using the same bands and
 * colours as the legend next to the viewer.
 */
export function plddtColor(score: number): string {
  const [veryHigh, confident, low, veryLow] = PLDDT_LEGEND;
  if (score > veryHigh.min) return veryHigh.color;
  if (score >= confident.min) return confident.color;
  if (score >= low.min) return low.color;
  return veryLow.color;
}

let schemeId: string | null = null;

/**
 * NGL colour scheme that paints every representation in the legend's bands.
 *
 * NGL's own `bfactor` scheme cannot be used: it stretches a gradient between the
 * lowest and highest score of the loaded structure and picks a different
 * gradient per representation, so the same colour means a different confidence
 * in every protein. Registered once; the registry is global to the NGL module.
 */
export function getPlddtColorScheme(): string {
  if (schemeId === null) {
    schemeId = NGL.ColormakerRegistry.addScheme(function (this: {
      atomColor: (atom: { bfactor: number }) => number;
    }) {
      this.atomColor = (atom) => parseInt(plddtColor(atom.bfactor).slice(1), 16);
    } as unknown as Parameters<typeof NGL.ColormakerRegistry.addScheme>[0]);
  }
  return schemeId;
}
