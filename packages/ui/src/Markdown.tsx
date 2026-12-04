import ReactMarkdown from "react-markdown";
import remarkGfm from "remark-gfm";

/** 渲染 Markdown：不执行 HTML，不加载外部图片，链接在新窗口打开。 */
export function Markdown({ children }: { children: string }) {
  return (
    <div className="prose">
      <ReactMarkdown
        remarkPlugins={[remarkGfm]}
        skipHtml
        components={{
          a: ({ href, children }) => (
            <a href={href} target="_blank" rel="noopener noreferrer">
              {children}
            </a>
          ),
          img: ({ alt }) => (
            <span className="text-2">[图片：{alt || "未加载外部资源"}]</span>
          ),
        }}
      >
        {children}
      </ReactMarkdown>
    </div>
  );
}
