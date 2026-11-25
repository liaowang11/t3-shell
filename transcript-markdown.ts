import type { Definition, Nodes, PhrasingContent, Root, Table } from "mdast";
import remarkGfm from "remark-gfm";
import remarkParse from "remark-parse";
import { unified } from "unified";

export type MarkdownCopyFormat = "code" | "markdown" | "csv";
const markdownParser = unified().use(remarkParse).use(remarkGfm, { singleTilde: false }).freeze();
const tablePipe = (value: string) => value.replaceAll("|", "\\|");

function inlineCode(value: string): string {
  let width = 1;
  for (const { 0: run } of value.matchAll(/`+/g)) width = Math.max(width, run.length + 1);
  const fence = "`".repeat(width);
  const pad = /^`|`$/.test(value) || (/^ .* $/.test(value) && /[^ ]/.test(value)) ? " " : "";
  return `${fence}${pad}${value}${pad}${fence}`;
}

function marked(value: string, delimiter: string): string {
  const core = value.trim();
  return core ? value.replace(core, () => `${delimiter}${core}${delimiter}`) : value;
}

function cellContent(nodes: ReadonlyArray<PhrasingContent>, format: "markdown" | "csv", definitions: ReadonlyMap<string, Definition>): string {
  let out = "";
  for (const node of nodes) {
    const markdown = format === "markdown";
    switch (node.type) {
      case "text":
        out += markdown ? tablePipe(node.value.replace(/\\(?=[!-/:-@[-`{-~\n]|$)|[`\[\]*]|(?<![\p{L}\p{N}])_|_(?![\p{L}\p{N}])|~(?=~)|(?<=~)~/gu, "\\$&")) : node.value;
        break;
      case "inlineCode":
        out += markdown ? inlineCode(tablePipe(node.value)) : node.value;
        break;
      case "strong":
      case "emphasis":
      case "delete": {
        const content = cellContent(node.children, format, definitions);
        out += markdown ? marked(content, node.type === "strong" ? "**" : node.type === "emphasis" ? "*" : "~~") : content;
        break;
      }
      case "link":
      case "linkReference": {
        const label = cellContent(node.children, format, definitions);
        const url = node.type === "link" ? node.url : definitions.get(node.identifier)?.url;
        if (!markdown || !url || !/^(?:https?:\/\/|mailto:)/i.test(url)) { out += label; break; }
        const shown = label.trim().replace(/\\([!-/:-@[-`{-~])/g, "$1");
        if (!shown) break;
        if (shown === url) out += tablePipe(url);
        else if (url === `mailto:${shown}` && /^[\w.+-]+@[\w-]+(?:\.[\w-]+)+(?<=[a-zA-Z])$/.test(shown)) out += shown;
        else out += `[${label.trim()}](${tablePipe(url.replace(/[\\()]/g, "\\$&"))})`;
        break;
      }
      case "image":
      case "imageReference": {
        const url = node.type === "image" ? node.url : definitions.get(node.identifier)?.url;
        if (markdown && node.alt && url) out += `![${tablePipe(node.alt)}](${tablePipe(url)})`;
        break;
      }
      case "break":
        if (markdown) out += " ";
        break;
    }
  }
  return out;
}

function definitionsIn(root: Root): Map<string, Definition> {
  const definitions = new Map<string, Definition>();
  const visit = (node: Nodes) => {
    if (node.type === "definition" && !definitions.has(node.identifier)) definitions.set(node.identifier, node);
    else if ("children" in node) node.children.forEach(visit);
  };
  visit(root);
  return definitions;
}

function serializeTable(table: Table, root: Root, format: "markdown" | "csv"): string {
  const definitions = definitionsIn(root);
  const width = table.children[0]?.children.length ?? 0;
  const result: string[] = [];
  for (const row of table.children) {
    const cells = Array.from({ length: width }, (_, i) => cellContent(row.children[i]?.children ?? [], format, definitions));
    if (format === "markdown") {
      result.push(`| ${cells.map((value) => value.replace(/\n+/g, " ").trim()).join(" | ")} |`);
      if (result.length === 1) {
        const alignment = cells.map((_, i) => table.align?.[i] === "center" ? ":---:" : table.align?.[i] === "right" ? "---:" : "---");
        result.push(`| ${alignment.join(" | ")} |`);
      }
    } else {
      result.push(cells.map((value) => {
        const text = value.replace(/\s+/g, " ").trim();
        return /[",]/.test(text) ? `"${text.replaceAll('"', '""')}"` : text;
      }).join(","));
    }
  }
  return result.join("\n");
}

export function copyMarkdownAt(markdown: string, characters: number, format: MarkdownCopyFormat): string | null {
  let offset = 0;
  for (const character of markdown) {
    if (characters-- === 0) break;
    offset += character.length;
  }
  const root = markdownParser.parse(markdown);
  let node: Nodes | undefined = root;
  while (node !== undefined) {
    if (format === "code" && node.type === "code") return node.value;
    if (format !== "code" && node.type === "table") return serializeTable(node, root, format);
    node = "children" in node ? (node.children as ReadonlyArray<Nodes>).find(({ position }) =>
      position?.start.offset !== undefined && position.end.offset !== undefined &&
      position.start.offset <= offset && offset <= position.end.offset) : undefined;
  }
  return null;
}
