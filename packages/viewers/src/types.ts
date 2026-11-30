export type AssetVersion = {
  id: string;
  asset_id: string;
  sha256: string;
  size: number;
  filename: string;
  media_type?: string;
  revision?: number;
  [key: string]: unknown;
};

export type UploadAsset = { id: string; current_version_id: string; revision: number; path: string };
export type UploadPanelProps = {
  projectID?: string;
  asset?: UploadAsset;
  onUploaded: (version: AssetVersion) => void;
  onClose?: () => void;
};
export type BatchUploadPanelProps = {
  projectID?: string;
  onUploaded: (version: AssetVersion) => void | Promise<void>;
  onClose?: () => void;
  onPendingChange?: (pending: boolean) => void;
};
export type EvidenceViewerProps = {
  versionID: string;
  filename?: string;
  mediaType?: string;
  anchor?: Record<string, unknown>;
  onClose?: () => void;
};
export type EvidenceSpan = { text: string; location: Record<string, unknown> };
export type ProcessingResult = {
  id: string; kind: string; status: string; created_at: string;
  is_fixture?: boolean; error_code?: string | null; spans: EvidenceSpan[];
};
export type ProcessingPage = {
  items: ProcessingResult[]; next_cursor?: string | null; selected_result_id?: string | null;
};
