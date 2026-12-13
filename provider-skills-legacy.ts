import { getProviderSlashCommandsForSlashMenu as getCommands } from "@t3tools/client-runtime/providerSkills";
import type { ServerProvider } from "@t3tools/contracts";

export { dedupeProviderSkillsByName, isProviderSkillUserInvocable } from "@t3tools/client-runtime/providerSkills";
export function getProviderSlashCommandsForSlashMenu(
  slashCommands: Parameters<typeof getCommands>[0],
  skills: Parameters<typeof getCommands>[1],
  _driver: ServerProvider["driver"],
) {
  return getCommands(slashCommands, skills);
}
