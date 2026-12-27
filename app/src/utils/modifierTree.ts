// app/src/utils/modifierTree.ts

interface RawModifierNode {
  id: string | number;
  label: string;
  children?: ReadonlyArray<{ id: string | number; label: string }> | null;
}

export interface ModifierTreeNode {
  id: string;
  label: string;
  children?: ModifierTreeNode[];
  [key: string]: unknown;
}

/**
 * The phenotype and variation-ontology lists arrive with "present: X" as the
 * parent and the other modifiers as its children. The pickers need "X" as the
 * parent with every modifier, "present" included, as a selectable child.
 */
export function transformModifierTree(nodes: unknown): ModifierTreeNode[] {
  if (!Array.isArray(nodes)) return [];
  return (nodes as RawModifierNode[]).map((node) => {
    const termName = node.label.replace(/^present:\s*/, '');
    const ontologyCode = String(node.id).replace(/^\d+-/, '');
    return {
      id: `parent-${ontologyCode}`,
      label: termName,
      children: [
        { id: String(node.id), label: `present: ${termName}` },
        ...(node.children ?? []).map((child) => ({
          id: String(child.id),
          label: `${child.label.replace(/:\s*.*$/, '')}: ${termName}`,
        })),
      ],
    };
  });
}
