// components/llm/LlmPromptViewer.spec.ts
import { describe, expect, it } from 'vitest';
import { mount } from '@vue/test-utils';
import { bootstrapStubs } from '@/test-utils';
import LlmPromptViewer from './LlmPromptViewer.vue';
import type { PromptTemplates, PromptType } from '@/types/llm';

const types: PromptType[] = [
  'functional_generation',
  'functional_judge',
  'phenotype_generation',
  'phenotype_judge',
];
const prompts = Object.fromEntries(
  types.map((type) => [
    type,
    {
      template_id: null,
      prompt_type: type,
      version: '1.0',
      template_text: `text of ${type}`,
      description: `about ${type}`,
    },
  ])
) as PromptTemplates;

describe('LlmPromptViewer', () => {
  it('shows a prompt without offering to change it', () => {
    const wrapper = mount(LlmPromptViewer, {
      props: { prompts },
      global: { stubs: bootstrapStubs },
    });

    expect(wrapper.html()).toContain('text of functional_generation');
    expect(wrapper.text()).toContain('about functional_generation');
    expect(wrapper.html()).toContain('readonly');
    expect(wrapper.find('button').exists()).toBe(false);
  });
});
