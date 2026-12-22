import { describe, expect, it } from 'vitest';
import { transformModifierTree } from './modifierTree';

describe('transformModifierTree', () => {
  it('lifts "present:" to the parent and makes every modifier a selectable child', () => {
    const result = transformModifierTree([
      {
        id: '12-HP:0001250',
        label: 'present: Seizure',
        children: [{ id: '12-HP:0001250-unc', label: 'uncertain: Seizure' }],
      },
    ]);

    expect(result).toEqual([
      {
        id: 'parent-HP:0001250',
        label: 'Seizure',
        children: [
          { id: '12-HP:0001250', label: 'present: Seizure' },
          { id: '12-HP:0001250-unc', label: 'uncertain: Seizure' },
        ],
      },
    ]);
  });

  it('handles nodes without children', () => {
    const result = transformModifierTree([{ id: '1-VO:0001', label: 'present: Missense' }]);
    expect(result[0].id).toBe('parent-VO:0001');
    expect(result[0].label).toBe('Missense');
    expect(result[0].children).toEqual([{ id: '1-VO:0001', label: 'present: Missense' }]);
  });

  it('turns numeric ids into the string ids the pickers compare against', () => {
    const [node] = transformModifierTree([{ id: 7, label: 'present: X', children: null }]);
    expect(node.children?.[0].id).toBe('7');
  });

  it.each([undefined, null, { data: [] }])('returns an empty list for %o', (input) => {
    expect(transformModifierTree(input)).toEqual([]);
  });
});
