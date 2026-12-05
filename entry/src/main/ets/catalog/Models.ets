export interface Video {
  id: string;
  title: string;
  channel: string;
  thumbnail: string;
  duration: string;
  kids: boolean;
}

export interface WatchParams {
  id: string;
  title: string;
  kids: boolean;
  shorts?: boolean;
  startPosition?: number;
  localPath?: string;
  localDuration?: number;
  localChannel?: string;
}

export interface SearchResults {
  videos: Video[];
  stale: boolean;
}
