/**
 * PokéScan : lit les confirmations de commande Pokémon dans TON Gmail et les donne à l'app.
 * Tourne dans ton compte Google. Lecture seule : n'envoie, ne modifie et ne supprime aucun mail.
 * Installation : voir README.md. L'adresse de l'application web est secrète, ne la publie pas.
 */
var SEARCH = '{pokemon pokémon cardmarket} subject:{commande order bestellung achat purchase facture rechnung invoice reçu confirmation remboursement refund annulation}';
var MAX_THREADS = 300;

function doGet() {
  var mails = [];
  for (var start = 0; start < MAX_THREADS; start += 100) {
    var threads = GmailApp.search(SEARCH, start, 100);
    GmailApp.getMessagesForThreads(threads).forEach(function (messages) {
      messages.forEach(function (m) {
        mails.push({ from: m.getFrom(), subject: m.getSubject(), date: m.getDate(), body: m.getPlainBody() });
      });
    });
    if (threads.length < 100) break;
  }
  return ContentService.createTextOutput(JSON.stringify({ orders: collectOrders(mails) }))
    .setMimeType(ContentService.MimeType.JSON);
}

/** À lancer une fois à la main : autorise l'accès à Gmail et montre ce qui est trouvé. */
function tester() {
  Logger.log(doGet().getContent());
}

// --- Lecture des mails (sans dépendance à Google, testée par test.js) ---

var CUR = '(?:CHF|EUR|USD|GBP|Fr\\.|€|\\$|£)';
var NUM = "\\d{1,3}(?:[ '’.,\\u00a0\\u202f]\\d{3})*[.,]\\d{2}(?!\\d)|\\d+[.,]\\d{2}(?!\\d)";

function amount(s) {
  var digits = s.replace(/[^\d]/g, '');
  return Number(digits) / 100;   // NUM impose toujours deux décimales
}

function currency(s, fallback) {
  if (!s) return fallback;
  return { '€': 'EUR', '$': 'USD', '£': 'GBP', 'FR.': 'CHF' }[s.toUpperCase()] || s.toUpperCase();
}

function clean(body) {
  return body.replace(/\r/g, '')
    .replace(/\[([^\]]*)\]\(https?:[^)]*\)/g, '$1').replace(/\(?\s*https?:\/\/\S+\s*\)?/g, '')
    .replace(/[|*]/g, ' ').replace(/[\u200b-\u200f\u034f\ufeff\u2060]/g, '')
    .split('\n').map(function (l) { return l.replace(/[ \t\u00a0]+/g, ' ').trim(); }).join('\n');
}

/** Shopify envoie pour toutes ses boutiques depuis la même adresse : on prend alors le nom affiché. */
function shopName(from) {
  var address = (from.match(/[^\s<>"]+@[^\s<>"]+/) || [''])[0].toLowerCase();
  var host = address.split('@')[1] || '';
  var label = from.replace(/<.*/, '').replace(/"/g, '').trim();
  if (/shopifyemail|mailjet|sendgrid|amazonses|gmail\./.test(host) && label) return label;
  return host.split('.').slice(-2).join('.') || label;
}

function orderNumber(subject, text) {
  var patterns = [
    /#\s?([A-Z0-9][A-Z0-9-]{2,})/gi,
    /(?:commande|order|bestellung|achat)\s*(?:n°|nr\.?|no\.?|number|num[ée]ro|r[ée]f\.?|:)\s*:?\s*#?([A-Z0-9][A-Z0-9-]{3,})/gi
  ];
  var sources = [subject, text];
  for (var i = 0; i < sources.length; i++) for (var j = 0; j < patterns.length; j++) {
    var found = Array.from(sources[i].matchAll(patterns[j])).map(function (m) { return m[1]; })
      .filter(function (n) { return /\d/.test(n) || n === n.toUpperCase(); });
    if (found.length) return found[0];
  }
  return null;
}

function findTotal(text, fallback) {
  var re = new RegExp('(?<![\\p{L}-])(?<!(?:sous|sub|prix|unit)[ -])(?:montant total|grand total|order total|total pay[ée]|total ttc|total|gesamtsumme|gesamtbetrag|gesamt)' +
    '\\s*(?:\\([^)\\d]*\\))?\\s*:?\\s*(' + CUR + ')?\\s*(' + NUM + ')\\s*(' + CUR + ')?', 'giu');
  var all = Array.from(text.matchAll(re));
  if (!all.length) return null;
  var m = all[all.length - 1];
  return { value: amount(m[2]), currency: currency(m[1] || m[3], fallback) };
}

function findItems(text) {
  var blocks = text.replace(/\n(?=- )/g, '\n\n').split(/\n\s*\n/)
    .map(function (b) { return b.replace(/\s+/g, ' ').trim(); }).filter(Boolean);
  var price = new RegExp('^' + CUR + '?\\s*(' + NUM + ')\\s*' + CUR + '?$', 'i');
  var inline = new RegExp('^(?:- )?(.+?)(?: ·)? (?:× ?(\\d+)|(\\d+) ?×)(?: ' + CUR + '? ?(?:' + NUM + '))? = ' + CUR + '? ?(' + NUM + ')', 'i');
  var items = [];
  blocks.forEach(function (b, i) {
    var m = b.match(inline), p;
    if (m) return items.push({ name: m[1], qty: Number(m[2] || m[3]), price: amount(m[4]) });
    m = b.match(/^(.+?) × ?(\d+)$/);
    if (m) {
      p = [blocks[i + 1], blocks[i + 2]].map(function (x) { return (x || '').match(price); }).filter(Boolean)[0];
      return items.push({ name: m[1], qty: Number(m[2]), price: p ? amount(p[1]) : null });
    }
    // Tableau : nom, prix unitaire, quantité, prix total
    p = (blocks[i + 3] || '').match(price);
    if (p && /\p{L}{3}/u.test(b) && price.test(blocks[i + 1]) && /^\d+$/.test(blocks[i + 2])) {
      items.push({ name: b, qty: Number(blocks[i + 2]), price: amount(p[1]) });
    }
  });
  return items;
}

function collectOrders(mails) {
  var orders = {}, refunds = {};
  mails.slice().sort(function (a, b) { return a.date - b.date; }).forEach(function (mail) {
    if (/paypal|klarna|twint/i.test(mail.from)) return;   // doublon du mail de la boutique
    var text = clean(mail.body), shop = shopName(mail.from);
    if (!/pok[ée]|cardmarket/i.test(mail.subject + ' ' + mail.from + ' ' + text)) return;
    var number = orderNumber(mail.subject, text);
    if (!number) return;
    var id = shop + '#' + number;
    if (/annul|rembours|cancel|refund|storn/i.test(mail.subject)) { refunds[id] = true; return; }
    var total = findTotal(text, /\.ch\b/i.test(mail.from) ? 'CHF' : 'EUR');
    if (!total) return;
    // Une commande donne plusieurs mails (reçue, payée, expédiée) : on garde le premier, complété si besoin.
    var items = findItems(text);
    if (orders[id]) { if (!orders[id].items.length) orders[id].items = items; return; }
    orders[id] = { id: id, shop: shop, number: number, date: mail.date.toISOString().slice(0, 10),
                   total: total.value, currency: total.currency, items: items };
  });
  return Object.keys(orders).map(function (id) {
    orders[id].refunded = !!refunds[id];
    return orders[id];
  }).sort(function (a, b) { return a.date < b.date ? 1 : -1; });
}

if (typeof module !== 'undefined') module.exports = { collectOrders: collectOrders };
