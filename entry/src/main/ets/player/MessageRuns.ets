export interface MessageRun {
  text: string;
  image: string;
}

// Runs are collected inside the YouTube document and rendered as ArkUI text and images.
export const MESSAGE_RUNS_SCRIPT = `
  const chatImage = value => {
    try {
      const parsed = new URL(value, 'https://www.youtube.com');
      if (parsed.protocol !== 'https:' || parsed.port || parsed.username || parsed.password) return '';
      const profileCdn = /^(yt[1-4]\\.(ggpht\\.com|googleusercontent\\.com)|lh3\\.googleusercontent\\.com)$/.test(parsed.hostname);
      const emojiCdn = (parsed.hostname === 'www.gstatic.com' && parsed.pathname.startsWith('/youtube/img/emojis/'))
        || (parsed.hostname === 'fonts.gstatic.com' && parsed.pathname.startsWith('/s/e/notoemoji/'));
      return profileCdn || emojiCdn ? parsed.href : '';
    } catch (_) {
      return '';
    }
  };
  const messageRuns = (container, limit) => {
    const runs = [];
    let left = limit;
    let images = 0;
    const append = (text, image = '') => {
      if (!text && !image) return;
      const chunk = text.slice(0, left);
      const previous = runs[runs.length - 1];
      if (!image && !chunk) return;
      if (!image && previous && !previous.image) previous.text += chunk;
      else runs.push({ text: chunk, image });
      left -= chunk.length;
    };
    const walk = node => {
      if (left <= 0) return;
      if (node.nodeType === 3) append(node.nodeValue || '');
      else if (node.nodeName === 'BR') append('\\n');
      else if (node.nodeName === 'IMG') {
        const fallback = node.getAttribute('alt') || node.getAttribute('aria-label') || node.title || '';
        const image = images < 48 ? chatImage(node.currentSrc || node.getAttribute('src') || '') : '';
        if (image) images++;
        append(fallback, image);
      } else if (node.nodeType === 1 && !node.hidden && !/^(?:SVG|STYLE|SCRIPT|NOSCRIPT|TEMPLATE)$/i.test(node.nodeName)) {
        for (const child of node.childNodes) walk(child);
      }
    };
    if (container) walk(container);
    return runs;
  };
`;
