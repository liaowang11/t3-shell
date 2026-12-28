// The favorites, hidden models and order that T3 keeps for its model pickers.
import { sortModelsForProviderInstance } from "@t3tools/client-runtime/model-ordering";
import type { ServerProvider, ServerSettings } from "@t3tools/contracts";
import { resolveModelFavoriteSlug, resolveModelPreferences } from "@t3tools/shared/serverSettings";

export interface ModelPlace {
  /** The place in a picker over all providers: favorites first, then each provider in its saved order. */
  readonly rank: number;
  readonly favorite: boolean;
  /** Left out unless asked for: hidden by the user, or an old model that the web picker folds away. */
  readonly hidden: boolean;
}

/** Each model's place in a picker, by the model itself. */
export function modelPlaces(settings: Pick<ServerSettings, "favorites" | "providerModelPreferences">,
  providers: ReadonlyArray<Pick<ServerProvider, "instanceId" | "models">>): ReadonlyMap<object, ModelPlace> {
  const { favorites, providerModelPreferences } = resolveModelPreferences(settings);
  const placed = providers.flatMap(({ instanceId, models }) => {
    const starred = new Set(favorites.filter(({ provider }) => provider === instanceId)
      .map((favorite) => resolveModelFavoriteSlug(providers, favorite)));
    const { hiddenModels = [], modelOrder = [] } = providerModelPreferences[instanceId] ?? {};
    return sortModelsForProviderInstance(models, { modelOrder }).map((model) => {
      const favorite = starred.has(model.slug);
      return { model, favorite,
        hidden: !model.isCustom && (hiddenModels.includes(model.slug) || (model.isLegacy === true && !favorite)) };
    });
  });
  return new Map([...placed.filter(({ favorite }) => favorite), ...placed.filter(({ favorite }) => !favorite)]
    .map(({ model, favorite, hidden }, rank) => [model, { rank, favorite, hidden }]));
}
