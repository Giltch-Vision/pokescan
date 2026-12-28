"""Calcule les alertes du jour : lit les prix, note les produits, écrit signals.json, envoie les notifs.

usage: daily.py <dossier d'état> [--notify] [--no-download]
Le dossier d'état (branche `data`) garde les relevés de prix et les alertes déjà envoyées."""
import datetime as dt
import gzip
import io
import json
import math
import os
import pathlib
import re
import shutil
import sys
import tempfile
import time
import unicodedata
from collections import defaultdict
from concurrent.futures import ThreadPoolExecutor
from urllib.parse import quote, quote_plus

import numpy as np
import requests

from features import NAMES, STEP, build, catalogue, eligible, kind

UA = {"User-Agent": "PokeScan/1.0 (application personnelle)"}
CM = "https://downloads.s3.cardmarket.com/productCatalog/"
HERE = pathlib.Path(__file__).parent
RENOTIFY_DAYS = 14
CHINESE = re.compile(r"\bC(?:BB|SV|SM|S)[\w.]*\dC\b|Gem Pack|Simplified Chinese|\bChinese\b", re.I)


def get(url, tries=3, **kw):
    for i in range(tries):
        try:
            r = requests.get(url, headers=UA, timeout=60, **kw)
            if r.status_code == 200:
                return r
            if r.status_code in (403, 404, 429):   # inutile (et impoli) d'insister
                break
        except requests.RequestException:
            pass
        time.sleep(3 * (i + 1))
    return None


def norm(s):
    s = unicodedata.normalize("NFKD", s).encode("ascii", "ignore").decode().lower()
    s = re.sub(r"\(exclusive\)|pokemon center", lambda m: "pc" if "center" in m[0] else "", s)
    return re.sub(r"[^a-z0-9]", "", s.replace("&", "and"))


# ---------- relevés TCGplayer (archives TCGCSV) ----------
def load_snap(state, day):
    f = state / "snaps" / f"{day}.json.gz"
    return json.loads(gzip.decompress(f.read_bytes())) if f.exists() else None


def fetch_snap(state, day):
    import py7zr
    r = get(f"https://tcgcsv.com/archive/tcgplayer/prices-{day}.ppmd.7z")
    if r is None:
        return None
    tmp = pathlib.Path(tempfile.mkdtemp())
    try:
        with py7zr.SevenZipFile(io.BytesIO(r.content)) as z:
            z.extract(path=tmp, targets=[n for n in z.getnames() if n.startswith(f"{day}/3/") and n.endswith("prices")])
        res = {}
        for p in tmp.rglob("prices"):
            for q in json.loads(p.read_text())["results"]:
                if q["marketPrice"] and q["marketPrice"] >= 3:
                    res[f'{q["productId"]}|{q["subTypeName"]}'] = [q["marketPrice"], q["lowPrice"]]
    finally:
        shutil.rmtree(tmp, ignore_errors=True)
    f = state / "snaps" / f"{day}.json.gz"
    f.parent.mkdir(exist_ok=True)
    f.write_bytes(gzip.compress(json.dumps(res).encode()))
    return res


def history(state, today, download):
    """14 relevés espacés de 14 jours, à 2 jours près, sinon téléchargés doucement."""
    base = None
    for back in range(0, 4):
        d = today - dt.timedelta(days=back)
        s = load_snap(state, d) or (fetch_snap(state, d) if download else None)
        if s:
            base = d
            break
    if base is None:
        raise SystemExit("Aucun relevé de prix récent disponible : pas d'alertes aujourd'hui.")
    snaps, missing = [s], 0
    for j in range(1, 14):
        want, found = base - dt.timedelta(days=STEP * j), None
        for off in (0, 1, -1, 2, -2):
            found = load_snap(state, want + dt.timedelta(days=off))
            if found:
                break
        if not found and download:
            time.sleep(6)
            found = fetch_snap(state, want)
        missing += not found
        snaps.append(found or {})
    if not snaps[1] or not snaps[2]:
        raise SystemExit("Historique récent incomplet : pas d'alertes fiables aujourd'hui.")
    for f in (state / "snaps").glob("*.gz"):    # on garde 200 jours
        if (today - dt.date.fromisoformat(f.name[:10])).days > 200:
            f.unlink()
    print(f"relevé du {base}, {13 - missing}/13 relevés passés")
    return base, snaps


def products(state, today, download):
    f = state / "products.json.gz"
    if f.exists():
        d = json.loads(gzip.decompress(f.read_bytes()))
        if (today - dt.date.fromisoformat(d["day"])).days < 7 or not download:
            return d
    groups = get("https://tcgcsv.com/tcgplayer/3/groups").json()["results"]
    out = []
    for g in groups:
        time.sleep(0.25)
        r = get(f"https://tcgcsv.com/tcgplayer/3/{g['groupId']}/products")
        for p in (r.json()["results"] if r else []):
            e = {k["name"]: k["value"] for k in p["extendedData"]}
            out.append(dict(id=p["productId"], name=p["name"], g=g["groupId"], rar=e.get("Rarity"), num=e.get("Number")))
    d = {"day": str(today), "groups": groups, "products": out}
    f.write_bytes(gzip.compress(json.dumps(d).encode()))
    return d


# ---------- forum ----------
def forum():
    topics = {}
    for u in ("latest.json", "top.json?period=weekly"):
        r = get("https://www.elitefourum.com/" + u)
        for t in (r.json()["topic_list"]["topics"] if r else []):
            topics[t["id"]] = dict(title=t["title"], url=f"https://www.elitefourum.com/t/{t['slug']}/{t['id']}",
                                   views=t["views"], replies=max(0, t["posts_count"] - 1))
        time.sleep(1)
    return sorted(topics.values(), key=lambda t: -t["views"])


def mentions(name, topics):
    if not name or len(name) < 4:
        return 0
    rx = re.compile(r"\b" + re.escape(name) + r"\b", re.I)
    return sum(bool(rx.search(t["title"])) for t in topics)


# ---------- notation ----------
def change(a, b):
    return round(a / b - 1, 3) if a and b else None


def pct(x):
    return f"{x * 100:+.0f} %"


def entry_quality(p):
    """Bon moment pour acheter ? Offre basse par rapport à la cote, prix pas en pleine flambée ni en chute."""
    pts, why, risk = 0, [], []
    trend, low, a7, a30 = p.get("trend"), p.get("low"), p.get("avg7"), p.get("avg30")
    if trend and low:
        gap = low / trend - 1
        if gap < -0.45:
            risk.append("Offre la plus basse très loin de la cote : souvent une carte abîmée ou dans une autre langue")
        elif gap < -0.08:
            pts += 8
            why.append(f"Offre Cardmarket {abs(gap) * 100:.0f} % sous la cote")
    if a7 and a30:
        w = a7 / a30 - 1
        if 0 <= w <= .15:
            pts += 5
            why.append(f"Demande européenne en hausse ({pct(w)} sur 7 j contre 30 j)")
        elif w > .35:
            pts -= 10
            risk.append(f"Flambée récente ({pct(w)}) : risque d'acheter au plus haut")
        elif w < -.15:
            pts -= 8
            risk.append(f"Prix européen en baisse ({pct(w)})")
    return pts, why, risk


def shops(q, trend, low, sealed, chinese=False):
    e = quote_plus(q)
    out = [dict(name="Cardmarket", url=f"https://www.cardmarket.com/fr/Pokemon/Products/Search?searchString={e}", priceEUR=low,
                note="Prix d'appel toutes langues ; choisis un vendeur pro ou très bien noté"),
           dict(name="eBay", url=f"https://www.ebay.fr/sch/i.html?_nkw={e}", priceEUR=None,
                note="Garantie client eBay ; vérifie les ventes réussies avant de payer")]
    if sealed and not chinese:
        out += [dict(name="Philibert", url=f"https://www.philibertnet.com/fr/recherche?search_query={e}", priceEUR=None, note="Boutique française"),
                dict(name="Playin", url="https://www.play-in.com/fr/gamme/3/pokemon", priceEUR=None, note="Boutique française"),
                dict(name="Fnac", url=f"https://www.fnac.com/SearchResult/ResultList.aspx?Search={e}", priceEUR=None, note="Choisis « vendu par Fnac »")]
    return out


def model_reasons(x):
    f = dict(zip(NAMES, x))
    why, risk = [], []
    if f["mom84"] > .08:
        why.append(f"Cote en hausse de {math.expm1(f['mom84']) * 100:.0f} % sur 3 mois")
    if -.4 < f["drawdown"] < -.12 and f["mom28"] > -.03:
        why.append(f"{abs(math.expm1(f['drawdown'])) * 100:.0f} % sous son plus haut de 6 mois, prix stabilisé")
    if f["set_mom84"] > .05:
        why.append("Tout le set prend de la valeur")
    if f["popularity"] > .5:
        why.append("Pokémon très demandé par rapport aux cartes de même rareté")
    if f["is_sealed"] and f["log_age"] > math.log(540):
        why.append("Set ancien : le scellé se raréfie")
    if f["volatility"] > .2:
        risk.append("Prix très variable")
    if f["young"]:
        risk.append("Set récent : les prix baissent souvent dans les premiers mois")
    return why, risk


def tcgdex(path):
    r = get("https://api.tcgdex.net/v2/" + path, tries=2)
    return r.json() if r else None


def main():
    state = pathlib.Path(sys.argv[1])
    state.mkdir(exist_ok=True)
    download = "--no-download" not in sys.argv
    today = dt.date.today()
    model = json.loads((HERE / "model.json").read_text(encoding="utf-8"))
    base, snaps = history(state, today, download)
    prod = products(state, today, download)
    cat = catalogue(prod["products"], prod["groups"])
    gname = {g["groupId"]: re.sub(r"^[A-Z0-9 &]+: ", "", g["name"]) for g in prod["groups"]}
    keys, X = build(snaps, base, cat)
    Z = (X - np.array(model["mean"])) / np.array(model["scale"])
    pred = Z @ np.array(model["coef"]) + model["intercept"]
    ok = eligible(X)
    sealed = X[:, NAMES.index("is_sealed")] == 1
    rank = np.zeros(len(pred))
    for m in (sealed & ok, ~sealed & ok):
        rank[m] = np.argsort(np.argsort(pred[m])) / max(1, m.sum() - 1)

    fx = get("https://api.frankfurter.dev/v1/latest?base=USD&symbols=EUR")
    usd = fx.json()["rates"]["EUR"] if fx else 0.93
    pool = ThreadPoolExecutor(6)
    jobs = [pool.submit(get, CM + u) for u in ("priceGuide/price_guide_6.json", "productList/products_nonsingles_6.json",
                                               "productList/products_singles_6.json")]
    talk = pool.submit(forum)
    guide_r, boxes_r, singles_r = [j.result() for j in jobs]
    if not (guide_r and boxes_r and singles_r):
        raise SystemExit("Prix Cardmarket indisponibles : pas d'alertes aujourd'hui.")
    guide = {p["idProduct"]: p for p in guide_r.json()["priceGuides"]}
    boxes = boxes_r.json()["products"]
    by_name = {norm(b["name"]): b["idProduct"] for b in boxes}
    topics = talk.result()
    box_hist = box_history(state, boxes, guide, today)

    def signal(i, eur, low, extra):
        k = keys[i]
        c = cat[int(k.split("|")[0])]
        pts, w2, risk2 = entry_quality(extra)
        why, risk = model_reasons(X[i])
        n = mentions(c["sp"] or gname[c["group"]], topics)
        if n:
            why.append(f"Cité dans {n} discussion{'s' if n > 1 else ''} récente{'s' if n > 1 else ''} sur Elite Fourum")
        score = int(np.clip(round(20 + 65 * rank[i]) + pts + min(5, 2 * n), 0, 100))
        now = snaps[0][k][0]
        past = lambda j: (snaps[j].get(k) or [None])[0]
        return dict(id=f"tp{k}", name=re.sub(r" - \d.*$", "", c["name"]), nameFr=None, setName=gname[c["group"]], setNameFr=None,
                    kind=kind(c["name"]) if c["sealed"] else (c["rarity"] or "Carte"),
                    image=f"https://tcgplayer-cdn.tcgplayer.com/product/{k.split('|')[0]}_in_1000x1000.jpg",
                    priceEUR=round(eur, 2), lowEUR=low, score=score, expected=round(float(pred[i]), 3),
                    change7=change(extra.get("avg7"), extra.get("avg30")), change30=change(now, past(2)), change90=change(now, past(6)),
                    reasons=(w2 + why) or ["Profil proche des produits qui ont le mieux progressé par le passé"], risks=risk + risk2,
                    shops=shops(f"{c['name'].split(' - ')[0]} {'' if c['sealed'] else (c['num'] or '').split('/')[0]}".strip(), eur, low, c["sealed"]))

    sets_en = {norm(x["name"]): x["id"] for x in tcgdex("en/sets") or []}
    sets_fr = {x["id"]: x["name"] for x in tcgdex("fr/sets") or []}

    # Scellé : prix européen par correspondance exacte du nom avec Cardmarket
    out_sealed = []
    for i in np.argsort(-pred):
        if not sealed[i] or not ok[i]:
            continue
        c = cat[int(keys[i].split("|")[0])]
        if c["pub"] > today:       # précommande : pas encore d'historique utile
            continue
        p = guide.get(by_name.get(norm(c["name"])))
        if not p or not p.get("trend"):
            continue
        s = signal(i, p["trend"], p.get("low"), p)
        s["setNameFr"] = sets_fr.get(sets_en.get(norm(s["setName"])))
        out_sealed.append(s)
        if len(out_sealed) >= 40:
            break

    # Cartes : prix européen et nom français via TCGdex
    picks, per_set = [], defaultdict(int)
    for i in np.argsort(-pred):
        if sealed[i] or not ok[i] or len(picks) >= 150:
            continue
        sid = sets_en.get(norm(gname[cat[int(keys[i].split("|")[0])]["group"]]))
        if sid and per_set[sid] < 8:
            per_set[sid] += 1
            picks.append((i, sid))
    details = dict(zip(per_set, pool.map(lambda x: tcgdex(f"en/sets/{x}") or {}, per_set)))
    numbers = {x: {c["localId"].lstrip("0"): c["id"] for c in d.get("cards", [])} for x, d in details.items()}

    def card(pick):
        i, sid = pick
        pid = int(keys[i].split("|")[0])
        cid = numbers[sid].get((cat[pid]["num"] or "").split("/")[0].lstrip("0"))
        d = cid and (tcgdex(f"fr/cards/{cid}") or tcgdex(f"en/cards/{cid}"))
        # On exige que TCGdex relie bien la carte au même produit TCGplayer.
        v = d and next((v for v in d.get("variants_detailed") or [] if (v.get("thirdParty") or {}).get("tcgplayer") == pid), None)
        p = v and ((v.get("pricing") or {}).get("cardmarket") or (d.get("pricing") or {}).get("cardmarket"))
        if not p or (p.get("trend") or 0) < 5 or not p.get("low") or not p.get("avg7") or not p.get("avg30"):
            return None
        # Peu échangée ou prix incohérent en Europe : on ne recommande pas.
        if not p.get("avg1") or p["low"] < .3 * p["trend"] or not .6 < p["avg7"] / p["avg30"] < 1.6:
            return None
        ratio = p["trend"] / (snaps[0][keys[i]][0] * usd)
        if not .4 < ratio < 2.5:   # les deux marchés parlent sûrement de deux versions différentes
            return None
        s = signal(i, p["trend"], p["low"], p)
        s["nameFr"], s["setNameFr"] = d["name"], d["set"]["name"]
        s["kind"] = d.get("rarity") or s["kind"]
        if d.get("image"):
            s["image"] = d["image"] + "/high.jpg"
        if ratio < .8:
            s["reasons"].insert(0, f"{(1 - ratio) * 100:.0f} % moins cher en Europe qu'aux États-Unis")
        released = details[sid].get("releaseDate")
        if released and (today - dt.date.fromisoformat(released)).days > 120:
            s["risks"] = [r for r in s["risks"] if not r.startswith("Set récent")]
        return s

    out_cards = [s for s in pool.map(card, picks) if s]

    out_cn = chinese(boxes, singles_r.json()["products"], guide, box_hist, today)
    for l in (out_cards, out_sealed, out_cn):
        l.sort(key=lambda s: -s["score"])
    feed = dict(generatedAt=dt.datetime.now(dt.timezone.utc).strftime("%d/%m/%Y %H:%M UTC"), usdToEur=usd,
                model=dict(horizonDays=model["horizonDays"], summary=model["summary"]),
                cards=out_cards[:20], sealed=out_sealed[:20], chinese=out_cn[:20], forums=topics[:8])
    assert feed["cards"] and feed["sealed"], "liste vide : une source a changé de format"
    (state / "signals.json").write_text(json.dumps(feed, ensure_ascii=False, indent=1), encoding="utf-8")
    print(len(out_cards), "cartes,", len(out_sealed), "scellés,", len(out_cn), "chinois")
    if "--notify" in sys.argv:
        notify(state, feed, today)


def box_history(state, boxes, guide, today):
    """Cardmarket ne donne pas de moyenne 7/30 j pour le scellé : on enregistre sa cote chaque jour."""
    f = state / "boxes.json.gz"
    h = json.loads(gzip.decompress(f.read_bytes())) if f.exists() else {}
    h[str(today)] = {str(b["idProduct"]): guide[b["idProduct"]]["trend"] for b in boxes
                     if CHINESE.search(b["name"]) and (guide.get(b["idProduct"]) or {}).get("trend")}
    h = {d: v for d, v in h.items() if (today - dt.date.fromisoformat(d)).days <= 100}
    f.write_bytes(gzip.compress(json.dumps(h).encode()))
    return h


def same_card_image(name):
    """Aucune base gratuite n'a les visuels chinois : on prend la carte anglaise qui a les mêmes attaques."""
    m = re.match(r"(.+?) \[(.+)\]", name)
    if not m:
        return None
    wanted = {norm(a) for a in m[2].split("|")}
    best = None
    for c in tcgdex(f"en/cards?name={quote(m[1])}") or []:
        # L'identifiant d'un set Pocket (jeu mobile) commence par A, B ou P-A.
        if not c.get("image") or re.match(r"(P-)?[AB]\d?[a-z]?-", c["id"]):
            continue
        d = tcgdex(f"en/cards/{c['id']}") or {}
        found = {norm(x.get("name") or "") for x in (d.get("attacks") or []) + (d.get("abilities") or [])}
        if wanted <= found:
            return c["image"] + "/high.jpg"
        if best is None and wanted & found:
            best = c["image"] + "/high.jpg"
    return best


def chinese(boxes, singles, guide, hist, today):
    """Exclusivités chinoises : pas assez d'historique pour le modèle, règle simple sur Cardmarket."""
    ex = {}
    for b in boxes:
        m = re.match(r"(C(?:BB|SV|SM|S)[\w.]*C): (.+?) (?:Booster|Box).*", b["name"])
        if m:
            ex[b["idExpansion"]] = m[2]

    def past(pid, days):
        near = [d for d in hist if abs((today - dt.date.fromisoformat(d)).days - days) <= 3 and str(pid) in hist[d]]
        return hist[near[0]][str(pid)] if near else None

    risks = ["Peu d'historique : fiabilité plus faible", "Contrefaçons fréquentes : achète à un vendeur très bien noté"]
    boxes_out, cards_out = [], []
    for b in boxes:
        p = guide.get(b["idProduct"]) or {}
        t, low = p.get("trend"), p.get("low")
        if not CHINESE.search(b["name"]) or "case" in b["name"].lower() or not (t and low) or t < 10 or low < .5 * t:
            continue
        w, m = change(t, past(b["idProduct"], 7)), change(t, past(b["idProduct"], 30))
        pts, why, risk = entry_quality(p)
        if m and .03 < m < .5:
            pts += 15
            why.append(f"Cote en hausse de {m * 100:.0f} % sur un mois")
        boxes_out.append((55 + pts, b, kind(b["name"]), ex.get(b["idExpansion"], "Exclusivité chinoise"), p, w, m, why or ["Produit exclusif à la Chine, coté en Europe"], risk))
    for b in singles:
        if b["idExpansion"] not in ex:
            continue
        p = guide.get(b["idProduct"]) or {}
        t, a7, a30, low = p.get("trend"), p.get("avg7"), p.get("avg30"), p.get("low")
        # avg1 = au moins une vente très récente
        if not (t and a7 and a30 and low and p.get("avg1")) or t < 8 or low < .5 * t or not -.05 <= a7 / a30 - 1 <= .35:
            continue
        w = a7 / a30 - 1
        pts, why, risk = entry_quality(p)
        cards_out.append((55 + 60 * min(w, .2) + pts, b, "Carte", ex[b["idExpansion"]], p, round(w, 3), None, ["Se vend régulièrement en Europe"] + why, risk))
    out = []
    for group in (boxes_out, cards_out):      # moitié scellé, moitié cartes
        for score, b, k, set_name, p, w, m, why, risk in sorted(group, key=lambda x: -x[0])[:10]:
            q = re.sub(r" \[.*", "", b["name"])
            image = same_card_image(b["name"]) if k == "Carte" else None
            out.append(dict(id=f"cm{b['idProduct']}", name=q, nameFr=None, setName=set_name, setNameFr=None, kind=k, image=image,
                            imageNote="Image de la version anglaise : l'illustration chinoise peut être différente" if image else None,
                            priceEUR=p["trend"], lowEUR=p["low"], score=int(np.clip(score, 0, 100)), expected=None, change7=w, change30=m,
                            change90=change(p["trend"], past(b["idProduct"], 90)), reasons=why, risks=risk + risks,
                            shops=shops(q if k != "Carte" else f"{q} {set_name}", p["trend"], p["low"], k != "Carte", chinese=True)))
    return out


def notify(state, feed, today):
    topic = os.environ.get("NTFY_TOPIC")
    if not topic:
        raise SystemExit("NTFY_TOPIC manquant")
    f = state / "sent.json"
    sent = json.loads(f.read_text()) if f.exists() else {}
    sent = {k: v for k, v in sent.items() if (today - dt.date.fromisoformat(v)).days < RENOTIFY_DAYS}
    eur = lambda v: f"{v:.2f}".replace(".", ",") + " €"

    def push(title, tag, items):
        items = [s for s in items if s["id"] not in sent]
        if not items:
            return
        body = "\n\n".join(f"{s['nameFr'] or s['name']} ({s['setNameFr'] or s['setName']})\n"
                           f"{s['kind']} · cote {eur(s['priceEUR'])}" + (f" · dès {eur(s['lowEUR'])}" if (s["lowEUR"] or 0) >= .55 * s["priceEUR"] else "") +
                           f" · score {s['score']}/100\n{s['reasons'][0]}" for s in items)
        r = requests.post("https://ntfy.sh/", timeout=30, json=dict(
            topic=topic, title=title, message=body, tags=[tag], click=items[0]["shops"][0]["url"],
            attach=items[0]["image"]) if items[0]["image"] else dict(topic=topic, title=title, message=body, tags=[tag], click=items[0]["shops"][0]["url"]))
        r.raise_for_status()
        for s in items:
            sent[s["id"]] = str(today)
        print("notif :", title, len(items))

    good = lambda l, n, m=75: [s for s in l if s["score"] >= m and s["id"] not in sent][:n]
    push("Cartes à regarder aujourd'hui", "flower_playing_cards", good(feed["cards"], 3))
    weekly = today.weekday() == 0
    push("Scellé de la semaine" if weekly else "Scellé à regarder aujourd'hui", "package", good(feed["sealed"], 4 if weekly else 2, 75 if weekly else 85))
    push("Exclusivités chinoises", "cn", good(feed["chinese"], 2, 70))
    f.write_text(json.dumps(sent))


if __name__ == "__main__":
    main()
