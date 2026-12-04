import type { NativeTransport } from '../../../packages/workbench/src/api';
import { workbenchNative } from '../../../packages/workbench/src/native';

/** 内嵌页的云端请求都经过原生桥转发，网页本身不直连云端（页面的 CSP 只允许 fde-workbench:）。 */
export const transport: NativeTransport = (request) => workbenchNative('request', request);
