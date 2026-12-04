import type { ReactNode } from "react";
import { ArrowRight } from "lucide-react";
import { Empty } from "./feedback";

export type TableRow = { id?: string; [key: string]: unknown };
export type Column<Row extends TableRow = TableRow> = {
  label: string;
  render: (row: Row) => ReactNode;
  numeric?: boolean;
};

const named = (row: TableRow) =>
  typeof row.title === "string" ? row.title : typeof row.name === "string" ? row.name : "详情";

export function Table<Row extends TableRow>({
  items,
  columns,
  onOpen,
}: {
  items: Row[];
  columns: Column<Row>[];
  onOpen?: (row: Row) => void;
}) {
  if (!items.length) return <Empty />;
  return (
    <div className="table-wrap">
      <div className="table-scroll">
        <table className="table">
          <thead>
            <tr>
              {columns.map((c) => (
                <th key={c.label} className={c.numeric ? "num" : undefined}>
                  {c.label}
                </th>
              ))}
              {onOpen && (
                <th>
                  <span className="sr-only">详情</span>
                </th>
              )}
            </tr>
          </thead>
          <tbody>
            {items.map((row, i) => (
              <tr key={row.id || i}>
                {columns.map((c) => (
                  <td key={c.label} className={c.numeric ? "num" : undefined}>
                    {c.render(row)}
                  </td>
                ))}
                {onOpen && (
                  <td>
                    <button
                      className="btn btn-ghost btn-sm"
                      onClick={() => onOpen(row)}
                      aria-label={`查看${named(row)}`}
                    >
                      查看
                      <ArrowRight className="i" />
                    </button>
                  </td>
                )}
              </tr>
            ))}
          </tbody>
        </table>
      </div>
    </div>
  );
}
