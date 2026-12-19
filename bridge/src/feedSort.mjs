const LIVE_NOW_RE = /\b(?:watching|live now|en directo|en vivo|en cours|gerade live|ao vivo|in diretta|op dit moment|na żywo|смотрят)\b|直播中|正在观看|正在觀看|視聴中|시청 중/i;
const UPCOMING_RE = /\b(?:scheduled|upcoming|premieres?|première|programad[oa]|geplant|em breve|in programma|gepland|zaplanowan|запланирован)\b|即将上映|即將上映|即将直播|即將直播|公開予定|예정/i;
const JUST_NOW_RE = /\b(?:just now|moments? ago|ahora mismo|hace un momento|à l'instant|gerade eben|agora mesmo|proprio ora|zojuist|przed chwilą|только что)\b|刚刚|剛剛|たった今|방금/i;

function parseUnitMinutes(unitRaw) {
  const u = String(unitRaw || '').toLowerCase();
  if (/^(?:sec|second|seconds|s|seg|segundos?|seconde?s?|sek|sekunden?|secondi|seconden|sekund\w*|секунд\w*|秒|초)/.test(u)) return 1 / 60;
  if (/^(?:min|minute|minutes|m|minutos?|minuten?|minuti|minut\w*|минут\w*|分|分钟|分鐘|분)/.test(u)) return 1;
  if (/^(?:hr|hrs|hour|hours|h|horas?|heure?s?|std|stunde?n?|ora|ore|uur|uren|godzin\w*|час\w*|小时|小時|時間|시간)/.test(u)) return 60;
  if (/^(?:day|days|d|d[ií]as?|jour?s?|tage?n?|giorn[oi]|dag(?:en)?|dni|dzień|дн\w*|день|天|日|일)/.test(u)) return 1440;
  if (/^(?:wk|wks|week|weeks|semanas?|semaines?|woche?n?|settiman[ae]|weken|tygodn\w*|tydzień|недел\w*|周|週|週間|주)/.test(u)) return 10080;
  if (/^(?:mo|mos|month|months|m[eê]s|meses|mois|monat(?:en?)?|mes[ei]|maand(?:en)?|miesi\w*|месяц\w*|个月|個月|か?月|개월|달)/.test(u)) return 43200;
  if (/^(?:yr|yrs|year|years|a[ñn]os?|ans?|ann[eé]es?|jahre?n?|ann[oi]|ja(?:ar|ren)|lat\w*|rok|год\w*|лет|年|년)/.test(u)) return 525600;
  return Number.POSITIVE_INFINITY;
}

export function parseRelativeAgeMinutes(stats, duration = '') {
  if (String(duration || '').toUpperCase() === 'LIVE') {
    return -2;
  }
  const raw = String(stats || '');
  if (!raw) return Number.POSITIVE_INFINITY;
  const parts = raw.split(/\s*[·•|]\s*/);
  for (let i = parts.length - 1; i >= 0; i--) {
    const seg = parts[i].trim();
    if (!seg) continue;
    if (LIVE_NOW_RE.test(seg)) return -2;
    if (UPCOMING_RE.test(seg)) return -1;
    if (JUST_NOW_RE.test(seg)) return 0;

    const numFirst = /(\d+(?:[.,]\d+)?)\s*(seconds?|secs?|minutes?|mins?|hours?|hrs?|days?|weeks?|wks?|months?|mos?|years?|yrs?|segundos?|minutos?|horas?|d[ií]as?|semanas?|mes(?:es)?|a[ñn]os?|secondes?|heures?|jours?|semaines?|mois|ans?|sekunden?|minuten?|stunden?|tag(?:e|en)?|wochen?|monat(?:e|en)?|jahr(?:e|en)?|secondi|minuti|ore|giorn[oi]|settiman[ae]|ann[oi]|seconden|uren|dag(?:en)?|weken|maand(?:en)?|ja(?:ar|ren)|sekund\w*|minut\w*|godzin\w*|dni|dzień|tygodn\w*|miesi\w*|lat\w*|rok|секунд\w*|минут\w*|час\w*|дн\w*|день|недел\w*|месяц\w*|год\w*|лет|秒|分钟|分鐘|分|小时|小時|時間|天|日|周|週|週間|个月|個月|か月|年|초|분|시간|일|주|개월|달|년)/i.exec(seg);
    if (numFirst && /(?:ago|hace|il y a|vor|há|fa|geleden|temu|назад|前|전)/i.test(seg)) {
      const val = Number.parseFloat(numFirst[1].replace(',', '.'));
      const factor = parseUnitMinutes(numFirst[2]);
      if (Number.isFinite(val) && Number.isFinite(factor)) {
        return val * factor;
      }
    }

    const singular = /\b(?:a|an|un|una|une|ein|eine|einem|einer|um|uma|een)\s+(second|minute|hour|day|week|month|year|segundo|minuto|hora|d[ií]a|semana|mes|a[ñn]o|seconde|heure|jour|semaine|mois|an|sekunde|stunde|tag|woche|monat|jahr|secondo|minuto|ora|giorno|settimana|mese|anno|seconde|minuut|uur|dag|week|maand|jaar)\b/i.exec(seg);
    if (singular && /(?:ago|hace|il y a|vor|há|fa|geleden|temu|назад)/i.test(seg)) {
      const factor = parseUnitMinutes(singular[1]);
      if (Number.isFinite(factor)) {
        return factor;
      }
    }
  }
  return Number.POSITIVE_INFINITY;
}

export function sortCardsChronologically(cards) {
  if (!Array.isArray(cards) || cards.length <= 1) {
    return Array.isArray(cards) ? cards : [];
  }
  return cards
    .map((card, index) => ({ card, index, age: parseRelativeAgeMinutes(card?.stats, card?.duration) }))
    .sort((a, b) => (a.age !== b.age ? a.age - b.age : a.index - b.index))
    .map((entry) => entry.card);
}
