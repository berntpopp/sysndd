import { describe, expect, it } from 'vitest';
import { mount } from '@vue/test-utils';
import TermSearch from './TermSearch.vue';

async function openSuggestions(modelValue: string, suggestions: string[]) {
  const wrapper = mount(TermSearch, {
    props: { modelValue, suggestions, matchCount: 1 },
    global: { stubs: { TableSearchInput: { template: '<input @focus="$emit(\'focus\')" />' } } },
  });
  await wrapper.find('input').trigger('focus');
  return wrapper;
}

describe('TermSearch suggestions', () => {
  it('highlights the matching part of a gene', async () => {
    const w = await openSuggestions('arid*', ['ARID1B', 'ARID1A']);
    const items = w.findAll('.suggestion-text');
    expect(items.map((i) => i.text())).toEqual(['ARID1A', 'ARID1B']);
    expect(items[0].find('strong').text()).toBe('ARID');
  });

  it('shows markup in a suggestion as text', async () => {
    const w = await openSuggestions('ab', ['ab<img src=x onerror=alert(1)>']);
    expect(w.find('.suggestion-text').text()).toBe('ab<img src=x onerror=alert(1)>');
    expect(w.find('img').exists()).toBe(false);
  });
});
