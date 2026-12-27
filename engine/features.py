"""Variables du modèle, partagées par l'entraînement et le calcul quotidien."""
import datetime as dt
import math
import re
from collections import defaultdict

import numpy as np

STEP = 14                       # jours entre deux relevés
LAGS = [0, 1, 2, 4, 6, 9, 13]   # relevés utilisés (jusqu'à 182 jours)
NAMES = ["mom14", "mom28", "mom56", "mom84", "mom126", "mom182", "drawdown", "volatility",
         "log_price", "log_age", "young", "ask_ratio", "set_mom28", "set_mom84",
         "popularity", "is_sealed", "sealed_mom84", "sealed_age"]
SKIP = re.compile(r"\bcase\b|code card|art bundle|\bset of\b|display case", re.I)


def kind(name):
    n = name.lower()
    if "elite trainer box" in n:
        return "UPC" if "ultra" in n else "ETB"
    if "ultra-premium" in n or "ultra premium" in n:
        return "UPC"
    if "booster box" in n or "display" in n:
        return "Display"
    if "bundle" in n:
        return "Bundle"
    if "blister" in n:
        return "Blister"
    if "tin" in n.split():
        return "Tin"
    if "booster pack" in n:
        return "Booster"
    if "collection" in n or "box" in n:
        return "Coffret"
    return "Scellé"


def species(name):
    """Nom du Pokémon sans suffixe (ex, V, VMAX...) ni numéro."""
    n = re.split(r" - | \(|\[", name)[0]
    n = re.sub(r"\b(ex|gx|v|vmax|vstar|v-union|break|lv\.?x|mega|m|radiant|dark|light|shining|"
               r"alolan|galarian|hisuian|paldean)\b", " ", n, flags=re.I)
    n = re.sub(r"^.*?'s ", "", n.strip())
    return " ".join(n.split()).lower()


def catalogue(products, groups):
    """productId -> infos utiles. Écarte codes en ligne et cartons de revendeur."""
    pub = {g["groupId"]: dt.date.fromisoformat(g["publishedOn"][:10]) for g in groups}
    out = {}
    for p in products:
        sealed = p["rar"] is None
        if p["rar"] == "Code Card" or SKIP.search(p["name"]):
            continue
        out[p["id"]] = dict(name=p["name"], group=p["g"], sealed=sealed, pub=pub[p["g"]],
                            rarity=p["rar"], num=p["num"], sp=None if sealed else species(p["name"]))
    return out


def build(snaps, day, cat, min_card=8, min_sealed=12):
    """snaps[i] = relevé d'il y a i*14 jours, {clé: [market, low]}. Retourne (clés, X)."""
    now = snaps[0]
    keys = []
    for k, (m, _) in now.items():
        c = cat.get(int(k.split("|")[0]))
        if c and m >= (min_sealed if c["sealed"] else min_card) and k in snaps[2] and k in snaps[1]:
            keys.append(k)
    logp = np.full((len(keys), 14), np.nan)
    for j, s in enumerate(snaps[:14]):
        for i, k in enumerate(keys):
            if k in s:
                logp[i, j] = math.log(s[k][0])
    mom = {}
    for lag in LAGS[1:]:
        mom[lag] = np.nan_to_num(np.clip(logp[:, 0] - logp[:, lag], -1.5, 1.5))
    draw = logp[:, 0] - np.nanmax(logp, axis=1)
    steps = -np.diff(logp, axis=1)
    vol = np.sqrt(np.nanmean(np.clip(steps, -1, 1) ** 2, axis=1))
    info = [cat[int(k.split("|")[0])] for k in keys]
    age = np.array([max(1, (day - c["pub"]).days) for c in info], float)
    sealed = np.array([c["sealed"] for c in info], float)

    def group_mean(vals):
        acc = defaultdict(list)
        for c, v in zip(info, vals):
            acc[c["group"]].append(v)
        avg = {g: float(np.median(v)) for g, v in acc.items()}
        return np.array([avg[c["group"]] for c in info])

    # Popularité : prime de prix du Pokémon par rapport aux cartes de même rareté.
    rar, per = defaultdict(list), defaultdict(list)
    for c, lp in zip(info, logp[:, 0]):
        if not c["sealed"]:
            rar[c["rarity"]].append(lp)
    base = {r: float(np.mean(v)) for r, v in rar.items()}
    for c, lp in zip(info, logp[:, 0]):
        if not c["sealed"]:
            per[c["sp"]].append(lp - base[c["rarity"]])
    pop = {s: sum(v) / (len(v) + 3) for s, v in per.items()}
    popv = np.array([0 if c["sealed"] else pop[c["sp"]] for c in info])
    ask = np.array([math.log(max(now[k][1] or now[k][0], .01) / now[k][0]) for k in keys])
    la = np.log(age)
    X = np.column_stack([mom[1], mom[2], mom[4], mom[6], mom[9], mom[13], draw, vol, logp[:, 0], la,
                         age < 120, np.clip(ask, -1, .5), group_mean(mom[2]), group_mean(mom[6]),
                         popv, sealed, sealed * mom[6], sealed * la]).astype(float)
    return keys, X


def eligible(X):
    """Écarte les prix erratiques (produits presque jamais vendus) et les flambées déjà passées."""
    f = {n: X[:, i] for i, n in enumerate(NAMES)}
    return ((f["volatility"] < .22) & (f["mom84"] < .7) & (f["mom28"] < .4) & (f["mom28"] > -.3)
            & (f["ask_ratio"] > -.7))
