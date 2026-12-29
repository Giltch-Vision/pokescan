// node apps-script/test.js — commandes inventées, mais mêmes mises en page que les vrais mails.
const assert = require('assert'), fs = require('fs'), path = require('path');
const m = { exports: {} };
new Function('module', fs.readFileSync(path.join(__dirname, 'depenses.gs'), 'utf8'))(m);
const { collectOrders } = m.exports;
const mail = (from, subject, day, body) => ({ from, subject, date: new Date(day + 'T10:00:00Z'), body });

const shopify = `Commande #1001\n\nMerci\n( https://x.ch/o?key=a#b1234 )\n\nPikachu 1/100 — Pokémon Set\nTest (TST) × 1\n\nHolo / FR\n\nCHF 4.50\n\nMew 2/100 — Pokémon Set (TST) × 2\n\nCHF 10.00\n\nSous-total\n\nCHF 14.50\n\nExpédition\n\nCHF 6.90\n\nTaxes\n\nCHF 1.50\n\nTotal\n\nCHF 21.40\n`;
const table = `| Commande : ABCDEFGHI Date 01.01.2026 |\n| Prix unitaire | Quantité | Prix total |\n\n| | PKM-1 | |\n\n| | *Pokemon - Coffret* | |\n\n| | CHF 1'249.90 | |\n\n| | 1 | |\n\n| | CHF 1'249.90 | |\n\n| | *TVA totale* | |\n\n| | CHF 18.75 | |\n\n| | *Total payé* | |\n\n| | CHF 1'249.90 | |\n`;
const dotted = `ta commande #5555.\n\n- Pokémon TCG: Elite Trainer Box - FR · 1 × CHF 89.90 = CHF 89.90\n- Classeur Noir · 2 × CHF 10.00 = CHF 20.00\n\nSous-total: CHF 109.90\nTotal: CHF 109.90\n`;
const woo = `[COMMANDE N°24500000000001] (1 JANVIER 2026)\n\nPokémon (FR) Display 36 Boosters × 1 = 209.95\n\nProtèges cartes 64 x 89 100\nSleeves × 1 = 2.85\n\nSous-total :\t 212.80\nRemise :\t -10.00\nExpédition :\t 1.95 via Poste\nTotal :\t 204.75 (dont 15.36 TVA)\n`;

const orders = collectOrders([
  mail('"poke.ch" <store+1@t.shopifyemail.com>', 'Commande #1001 confirmée', '2026-01-04', shopify),
  mail('The Shop <contact@theshop.ch>', '[The Shop] Confirmation de commande', '2026-01-03', table),
  mail('Toys <service@toys.ch>', 'Confirmation de commande #5555', '2026-01-02', dotted),
  mail('Toys <service@toys.ch>', 'Remboursement commande #5555', '2026-01-09', 'Pokémon'),
  mail('Jeu <a@jeu.ch>', '🎉 Merci pour ta commande', '2026-01-01', woo),
  mail('a@jeu.ch', '📦 Ta commande est en préparation !', '2026-01-02', woo),          // même commande
  mail('PayPal <service@paypal.com>', 'Reçu', '2026-01-04', shopify),                     // doublon
  mail('Pub <news@toys.ch>', 'Première commande ?', '2026-01-05', 'Pokémon dès CHF 9.90'), // publicité
  mail('Autre <a@autre.ch>', 'Commande #777', '2026-01-05', 'Chaise\nTotal: CHF 50.00'),   // pas Pokémon
]);
assert.deepStrictEqual(orders.map(o => [o.shop, o.number, o.total, o.currency, o.refunded]), [
  ['poke.ch', '1001', 21.4, 'CHF', false], ['theshop.ch', 'ABCDEFGHI', 1249.9, 'CHF', false],
  ['toys.ch', '5555', 109.9, 'CHF', true], ['jeu.ch', '24500000000001', 204.75, 'CHF', false]]);
assert.deepStrictEqual(orders.map(o => o.items.map(i => [i.name, i.qty, i.price])), [
  [['Pikachu 1/100 — Pokémon Set Test (TST)', 1, 4.5], ['Mew 2/100 — Pokémon Set (TST)', 2, 10]],
  [['Pokemon - Coffret', 1, 1249.9]],
  [['Pokémon TCG: Elite Trainer Box - FR', 1, 89.9], ['Classeur Noir', 2, 20]],
  [['Pokémon (FR) Display 36 Boosters', 1, 209.95], ['Protèges cartes 64 x 89 100 Sleeves', 1, 2.85]]]);
console.log('ok');
