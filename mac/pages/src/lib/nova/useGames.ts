"use client";

import { failureText } from "@/lib/nova/failureText";
import { useEffect, useState } from "react";
import { BridgeEvents, BridgeMethods, isNovaBridge, type Game, type GamesStatus, type GameSettings, type NovaBridge } from "@/bridge/types";
import { toast } from "./useNova";

function findBridge(): NovaBridge | null {
  if (typeof window === "undefined") return null;
  const candidate = (window as unknown as { nova?: unknown }).nova;
  return isNovaBridge(candidate) ? candidate : null;
}

const isGames = (value: unknown): value is GamesStatus => Array.isArray((value as GamesStatus | null)?.games);

/** The games on the cloud PC, or null while unknown and in builds without them. */
export function useGames() {
  const [bridge] = useState(findBridge);
  const [status, setStatus] = useState<GamesStatus | null>(null);

  useEffect(() => {
    if (!bridge) return;
    let alive = true;
    const take = (value: unknown) => {
      if (alive && isGames(value)) setStatus(value);
    };
    const off = bridge.on(BridgeEvents.gamesChanged, take);
    void bridge.invoke(BridgeMethods.gamesList).then(take, () => {});
    return () => {
      alive = false;
      off();
    };
  }, [bridge]);

  const call = async (method: string, payload?: unknown): Promise<boolean> => {
    try {
      const next = await bridge?.invoke(method, payload);
      if (isGames(next)) setStatus(next);
      return true;
    } catch (error) {
      toast.error("That did not work", failureText(error));
      return false;
    }
  };

  const setSettings = async (game: Game, settings: GameSettings): Promise<boolean> => {
    try {
      const result = await bridge?.invoke<{ games: GamesStatus; mouseNow: boolean | null }>(
        BridgeMethods.gamesSetSettings,
        { id: game.id, settings },
      );
      if (!result || !isGames(result.games)) return false;
      setStatus(result.games);
      if (result.mouseNow === false) {
        toast.error("Saved for next time", "The stream did not take the mouse change now.");
      }
      return true;
    } catch (error) {
      toast.error("Could not save your changes", failureText(error));
      return false;
    }
  };

  return {
    status,
    /** Resolves to false when the app refused, after telling the person why. */
    play: (game: Game) => call(BridgeMethods.gamesPlay, { id: game.id }),
    cancel: () => call(BridgeMethods.gamesCancel),
    show: (game: Game, shown: boolean) => call(BridgeMethods.gamesShow, { id: game.id, shown }),
    setSettings,
  };
}

/** Drops a game that was clicked but never started. */
export function forgetGame() {
  void findBridge()?.invoke(BridgeMethods.gamesCancel).catch(() => {});
}

/** Pictures by tag. A changed picture has a new tag, so nothing here goes stale. */
const pictures = new Map<string, string>();

/** The picture of a game as an image address; null while loading or without one. */
export function useGamePicture(game: Game): string | null {
  const { id, art } = game;
  const [, redraw] = useState(0);

  useEffect(() => {
    if (!art || pictures.has(art)) return;
    let alive = true;
    void findBridge()
      ?.invoke<{ data?: string } | null>(BridgeMethods.gamesArt, { id })
      .then((picture) => {
        if (!picture?.data?.startsWith("data:image/")) return;
        pictures.set(art, picture.data);
        if (alive) redraw((n) => n + 1);
      })
      .catch(() => {});
    return () => {
      alive = false;
    };
  }, [id, art]);

  return art ? (pictures.get(art) ?? null) : null;
}
