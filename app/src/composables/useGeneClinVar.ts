// app/src/composables/useGeneClinVar.ts
import { getGnomadClinvarVariants } from '@/api/external';
import type { ClinVarVariant } from '@/types/external';
import { useGeneExternalSource, type GeneSymbolInput } from './useGeneExternalSource';
import type { ResourceState } from './useResource';

export function useGeneClinVar(symbol: GeneSymbolInput): ResourceState<ClinVarVariant[] | null> {
  return useGeneExternalSource(
    'clinvar',
    symbol,
    async (gene, signal) => (await getGnomadClinvarVariants(gene, { signal }))?.variants
  );
}
