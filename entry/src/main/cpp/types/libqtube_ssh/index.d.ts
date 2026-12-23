export interface SshTestResult {
  ok: boolean;
  banner: string;
  hostKeySha256?: string;
  error: string;
}

export interface SshExecResult {
  ok: boolean;
  exitCode: number;
  hostKeySha256?: string;
  stdout: string;
  stderr: string;
  error: string;
}

export const testConnection: (
  host: string,
  port: number,
  username: string,
  password: string,
  expectedHostKeySha256?: string
) => Promise<SshTestResult>;

export const uploadAndExec: (
  host: string,
  port: number,
  username: string,
  password: string,
  remoteBundlePath: string,
  bundleBytes: Uint8Array | ArrayBuffer | null,
  command: string,
  onLog?: (line: string) => void,
  expectedHostKeySha256?: string
) => Promise<SshExecResult>;
