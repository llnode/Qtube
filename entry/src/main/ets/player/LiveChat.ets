import { MESSAGE_RUNS_SCRIPT, MessageRun } from './MessageRuns';

export interface LiveChatMessage {
  id: string;
  author: string;
  avatar: string;
  message: string;
  time: string;
  runs: MessageRun[];
  badges: MessageRun[];
  sticker: string;
  stickerLabel: string;
}

export function readLiveChat(videoId: string): string {
  return `(() => {
    if (location.origin !== 'https://www.youtube.com' ||
        new URLSearchParams(location.search).get('v') !== ${JSON.stringify(videoId)}) return '';
    const frame = document.querySelector('ytd-live-chat-frame iframe, iframe#chatframe');
    const chat = frame?.contentDocument;
    if (!chat) return '';
    ${MESSAGE_RUNS_SCRIPT}
    const text = (node, limit) => (node?.textContent || '').trim().slice(0, limit);
    const rows = chat.querySelectorAll('yt-live-chat-text-message-renderer, yt-live-chat-paid-message-renderer, ' +
      'yt-live-chat-membership-item-renderer, yt-live-chat-paid-sticker-renderer, yt-live-chat-sponsorships-gift-purchase-announcement-renderer');
    return JSON.stringify(Array.from(rows).slice(-120).map(row => {
      const author = text(row.querySelector('#author-name'), 80);
      const message = row.querySelector('#message') || row.querySelector('#header-subtext, #header-primary-text');
      const time = text(row.querySelector('#timestamp'), 18);
      const photo = row.querySelector('#author-photo img');
      const avatar = photo?.currentSrc || photo?.src || '';
      const model = row.data || row.__data?.data || {};
      const domRuns = messageRuns(message, 500);
      const modelRuns = (model.message?.runs || []).slice(0, 48).map(run => ({
        text: (run.text || run.emoji?.shortcuts?.[0] || run.emoji?.emojiId || '').slice(0, 500),
        image: chatImage(run.emoji?.image?.thumbnails?.at(-1)?.url || '')
      })).filter(run => run.text || run.image);
      const runs = modelRuns.some(run => run.image) && !domRuns.some(run => run.image) ? modelRuns : domRuns;
      const body = runs.map(run => run.text).join('').trim();
      const stickerNode = row.querySelector('#sticker img, #sticker-img img, img#sticker-img, img#sticker');
      const sticker = chatImage(stickerNode?.currentSrc || stickerNode?.src || model.sticker?.thumbnails?.at(-1)?.url || '');
      const stickerLabel = (stickerNode?.alt || model.sticker?.accessibility?.accessibilityData?.label || '').slice(0, 100);
      const badges = Array.from(row.querySelectorAll('#author-badges yt-live-chat-author-badge-renderer')).slice(0, 4)
        .map(item => {
          const icon = item.querySelector('img');
          const data = item.data || item.__data?.data || {};
          return {
            image: chatImage(icon?.currentSrc || icon?.src || data.customThumbnail?.thumbnails?.at(-1)?.url || ''),
            text: (item.getAttribute('aria-label') || item.getAttribute('title') || data.tooltip || icon?.alt || '').slice(0, 80)
          };
        }).filter(item => item.image || item.text);
      return { id: row.id || (time + author + body + sticker), author, avatar: chatImage(avatar),
        message: body, time, runs, badges, sticker, stickerLabel };
    }).filter(row => row.author && (row.runs.length || row.sticker || row.stickerLabel)));
  })()`;
}

export function decodeLiveChat(response: string): LiveChatMessage[] {
  const value = response.startsWith('"') ? JSON.parse(response) as string : response;
  return value ? JSON.parse(value) as LiveChatMessage[] : [];
}
