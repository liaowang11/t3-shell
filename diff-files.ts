// Which files of a Git patch are tests, by the rule T3's web client hides them with.
import { isTestChangedFile } from "@t3tools/shared/changedFileKind";
import { unquoteGitPatchPath } from "@t3tools/shared/gitPatchPath";

/** The path of a header line without its side (`a/` or `b/`), or undefined for no file. */
function side(line: string | undefined): string | undefined {
  const path = line === undefined ? undefined : unquoteGitPatchPath(line.replace(/\t$/, ""));
  return path === undefined || path === "/dev/null" ? undefined : path.replace(/^[ab]\//, "");
}

/** The paths of the test files, mocks and fixtures that PATCH changes. */
export function testFiles(patch: string): string[] {
  const paths = patch.split(/^(?=diff --git )/m).map((section) => {
    const header = section.split(/^@@/m, 1)[0]!;
    const line = (start: string) => new RegExp(`^${start} (.*)$`, "m").exec(header)?.[1];
    const moved = line("(?:rename|copy) to");
    return (moved === undefined ? undefined : unquoteGitPatchPath(moved)) ?? side(line("\\+\\+\\+")) ?? side(line("---"))
      // A file without text changes: both names are its own.
      ?? /^diff --git a\/(.+) b\/\1$/m.exec(header)?.[1]
      ?? side(/^diff --git ("a\/(.+)") "b\/\2"$/m.exec(header)?.[1]);
  });
  return paths.filter((path) => path !== undefined && isTestChangedFile(path)) as string[];
}

/** What a reply about PATCH says of its test files: nothing when it has none. */
export const withTestFiles = (patch: string) => {
  const tests = testFiles(patch);
  return tests.length ? { tests } : {};
};
