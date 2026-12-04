import { readPreference, writePreference } from '../../../workbench/src/native';
import type { PreferenceStore } from './types';

/** Mac 上走原生偏好（按账号存在本机），Web 上走浏览器的 localStorage。两边用同一套键。 */
export const preferences: PreferenceStore = {
  get: <T,>(key: string) => readPreference<T>(key, true),
  set: async (key, value) => { await writePreference(key, value, true); },
};
