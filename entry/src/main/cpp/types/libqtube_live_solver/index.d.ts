interface PrepareResult {
  prepared: boolean;
}

export function preprocessPlayer(source: string): Promise<string>;
export function preparePlayer(id: string, source: string): Promise<PrepareResult>;
export function decodeBatch(id: string, signatures: string[], tokens: string[]): Promise<string>;
export function evictPlayer(id: string): Promise<void>;
export function isSecureShieldMode(): boolean;
export function shutdown(): Promise<void>;
