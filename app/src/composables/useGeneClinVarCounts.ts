// app/src/composables/useGeneClinVarCounts.ts
//
// Lightweight ClinVar classification-counts hook used by the GeneClinVarCard
// summary tile: a sub-1KB payload of per-classification counts instead of the
// full ~520KB variant list, which useGeneClinVar fetches for the
// protein/structure plots.
//
// See .planning/perf/2026-04-26-deep-load-analysis.md (P1.3).
import { getGnomadClinvarSummary, type ClinVarSummary } from '@/api/external';
import { useGeneExternalSource, type GeneSymbolInput } from './useGeneExternalSource';
import type { ResourceState } from './useResource';

export function useGeneClinVarCounts(
  symbol: GeneSymbolInput
): ResourceState<ClinVarSummary | null> {
  return useGeneExternalSource(
    'clinvar-counts',
    symbol,
    (gene, signal) => getGnomadClinvarSummary(gene, { signal }),
    (payload) => (typeof payload.variant_count === 'number' ? payload : undefined)
  );
}
