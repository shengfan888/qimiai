/**
 * packages/ui：展示组件和兼容回退。只管"长什么样"：不请求数据、不引用 packages/workbench（check-boundaries 会查）。
 * 样式在 ../styles/index.css，由应用入口引入，这里不引 CSS。
 */
export { labels, date, size } from "./format";
export { Status } from "./Status";
export { Markdown } from "./Markdown";
export { ErrorNotice, Empty, Loading } from "./feedback";
export { Header } from "./Header";
export { Dialog } from "./Dialog";
export { Table, type Column, type TableRow } from "./Table";
export { Menu, MenuItem, MenuLabel, MenuSeparator } from "./Menu";
export { useAutosize } from "./useAutosize";
export { installCompat, fitTextarea, setPopoverAnchor, compatState } from "./compat";
