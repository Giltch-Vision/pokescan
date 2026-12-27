"""Test sur le passé : entraîne sur l'ancien, évalue sur des dates jamais vues.
usage: backtest.py <dossier relevés> <products.json> [horizon en relevés] [sortie.json]"""
import datetime as dt
import json
import pathlib
import sys

import numpy as np
from sklearn.ensemble import HistGradientBoostingRegressor
from sklearn.linear_model import Ridge
from sklearn.preprocessing import StandardScaler

from features import NAMES, STEP, build, catalogue, eligible


def spearman(a, b):
    r = lambda x: np.argsort(np.argsort(x))
    return float(np.corrcoef(r(a), r(b))[0, 1])


def main():
    folder, prod = pathlib.Path(sys.argv[1]), json.load(open(sys.argv[2]))
    H = int(sys.argv[3]) if len(sys.argv) > 3 else 6
    cat = catalogue(prod["products"], prod["groups"])
    files = {dt.date.fromisoformat(f.stem): f for f in folder.glob("2*.json")}
    days = sorted(files)
    S = {d: json.load(open(files[d])) for d in days}
    rows = []
    for i in range(13, len(days) - H):
        d = days[i]
        if (days[i + H] - days[i - 13]).days != (13 + H) * STEP:
            continue
        keys, X = build([S[days[i - j]] for j in range(14)], d, cat)
        fut = S[days[i + H]]
        good = eligible(X)
        ok = [n for n, k in enumerate(keys) if k in fut and good[n]]
        # Prix d'achat réaliste : si l'offre la plus basse dépasse la cote, on paie l'offre.
        buy = lambda q: max(q[0], q[1] or q[0])
        y = np.array([np.log(fut[keys[n]][0] / buy(S[d][keys[n]])) for n in ok])
        rows.append((d, X[ok], np.clip(y, -1.5, 1.5)))
    print("dates", len(rows), rows[0][0], "->", rows[-1][0], "horizon", H * STEP, "j")
    n_test = max(6, len(rows) // 3)
    test = rows[-n_test:]
    train = [r for r in rows if r[0] + dt.timedelta(days=H * STEP) <= test[0][0]]  # pas de fuite
    # cible relative au marché du jour : on cherche les meilleurs, pas la tendance globale
    rel = lambda r: r[2] - np.median(r[2])
    Xt, yt = np.vstack([r[1] for r in train]), np.concatenate([rel(r) for r in train])
    print("train", len(train), "dates", len(yt), "lignes ; test", n_test, "dates depuis", test[0][0])
    sc = StandardScaler().fit(Xt)
    models = {"ridge": Ridge(alpha=50).fit(sc.transform(Xt), yt),
              "gbm": HistGradientBoostingRegressor(max_depth=4, max_iter=150, learning_rate=.05,
                                                   min_samples_leaf=200, random_state=0).fit(Xt, yt)}
    preds = {"ridge": lambda X: models["ridge"].predict(sc.transform(X)), "gbm": models["gbm"].predict,
             "momentum84 (repère)": lambda X: X[:, 3], "hasard (repère)": lambda X: np.random.default_rng(0).random(len(X))}
    res = {}
    for label, mask in [("cartes", 0), ("scellé", 1)]:
        for name, f in preds.items():
            ic, top, allm, win = [], [], [], []
            for d, X, y in test:
                m = X[:, 15] == mask
                p, yy = f(X[m]), y[m]
                best = np.argsort(-p)[:20]
                ic.append(spearman(p, yy)); top.append(np.median(np.expm1(yy[best])))
                allm.append(np.median(np.expm1(yy))); win.append(np.mean(yy[best] > np.log(1.1)))
            res[f"{label}/{name}"] = dict(ic=round(float(np.mean(ic)), 3), pire_top=round(float(100 * min(top)), 1),
                                          top20=round(float(100 * np.mean(top)), 1), marche=round(float(100 * np.mean(allm)), 1),
                                          plus10=round(float(100 * np.mean(win))))
            print(f"{label:7s} {name:22s}", res[f"{label}/{name}"])
    if len(sys.argv) > 4:
        # Modèle final : réentraîné sur toutes les dates ; les chiffres affichés viennent du test ci-dessus.
        XA, yA = np.vstack([r[1] for r in rows]), np.concatenate([rel(r) for r in rows])
        sa = StandardScaler().fit(XA)
        fin = Ridge(alpha=50).fit(sa.transform(XA), yA)
        c, b = res["cartes/ridge"], res["scellé/ridge"]
        fmt = lambda v: f"{v:+.1f} %".replace(".", ",")
        txt = (f"Test sur {n_test} dates passées jamais vues par le modèle, à {H * STEP} jours, achat au prix réellement affiché, avant frais : "
               f"cartes choisies {fmt(c['top20'])} (médiane du marché {fmt(c['marche'])}), "
               f"scellé choisi {fmt(b['top20'])} (marché {fmt(b['marche'])}). Prix américains. Le passé ne garantit rien.")
        if b["top20"] < 5:
            txt = txt.replace(" Prix américains.", " Frais de vente et de port non déduits : sur 3 mois le scellé n'a pas été "
                                                   "rentable, il se juge sur le long terme. Prix américains.")
        json.dump(dict(names=NAMES, mean=sa.mean_.round(6).tolist(), scale=sa.scale_.round(6).tolist(),
                       coef=fin.coef_.round(6).tolist(), intercept=float(fin.intercept_), horizonDays=H * STEP,
                       summary=txt, backtest=res, trainedUntil=str(rows[-1][0])),
                  open(sys.argv[4], "w", encoding="utf-8"), ensure_ascii=False, indent=1)
        print(txt)
    print("poids ridge", dict(zip(NAMES, models["ridge"].coef_.round(3))))


main()
