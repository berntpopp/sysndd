// app/src/composables/useGeneClinVar.ts
import { getGnomadClinvarVariants } from '@/api/external';
import type { ClinVarVariant } from '@/types/external';
import { useGeneExternalSource, type GeneSymbolInput } from './useGeneExternalSource';
import type { ResourceState } from './useResource';

export function useGeneClinVar(symbol: GeneSymbolInput): ResourceState<ClinVarVariant[] | null> {
  return useGeneExternalSource(
    'clinvar',
    symbol,
    (gene, signal) => getGnomadClinvarVariants(gene, { signal }),
    (payload) => (Array.isArray(payload.variants) ? payload.variants : undefined)
  );
}
