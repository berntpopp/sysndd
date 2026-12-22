// components/analyses/countChartLinks.ts
//
// Links from a bar of the phenotype and variant count charts to the table with
// the entities behind it. The filters repeat what the count endpoints apply, so
// the table lists as many entities as the bar shows. No trailing slash: returnTo
// only accepts `/Entities?…` and `/Phenotypes?…`.

const COUNTED_ENTITIES = 'contains(ndd_phenotype_word,Yes),any(category,Definitive)';

/** modifier_list ids of present, variable and rare; absent and uncertain are not counted. */
const OBSERVED_MODIFIER_IDS = [1, 3, 4];

export function phenotypeCountLink(phenotypeId: string): string {
  const terms = OBSERVED_MODIFIER_IDS.map((id) => `${id}-${phenotypeId}`).join(',');
  return `/Phenotypes?sort=entity_id&filter=${COUNTED_ENTITIES},any(modifier_phenotype_id,${terms})&page_after=0&page_size=10`;
}

/** The API leaves absent and uncertain terms out of a vario_id filter itself. */
export function variantCountLink(varioId: string): string {
  return `/Entities?sort=entity_id&filter=${COUNTED_ENTITIES},any(vario_id,${varioId})&page_after=0&page_size=10`;
}
