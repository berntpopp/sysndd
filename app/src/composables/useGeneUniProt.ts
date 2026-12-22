// app/src/composables/useGeneUniProt.ts
import { getUniprotDomains, type UniProtData } from '@/api/external';
import { useGeneExternalSource, type GeneSymbolInput } from './useGeneExternalSource';
import type { ResourceState } from './useResource';

export function useGeneUniProt(symbol: GeneSymbolInput): ResourceState<UniProtData | null> {
  return useGeneExternalSource('uniprot', symbol, async (gene, signal) => {
    const data = await getUniprotDomains(gene, { signal });
    return data?.domains ? data : null;
  });
}
