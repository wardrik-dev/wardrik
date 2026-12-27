"""Write the Python SDK's reference from its source, into src/content/docs/sdk/python/.

python3 python-reference.py

The script reads the source without importing it, so it needs only Python 3.11 or later.
"""

import ast
import json
import re
import shutil
import textwrap
from dataclasses import dataclass
from pathlib import Path

DOCS = Path(__file__).resolve().parent
SDK = DOCS.parent / "sdk/python"
SOURCE = SDK / "src/wardrik"
OUT = DOCS / "src/content/docs/sdk/python"
URL = "/sdk/python"

CLASSES = {
    "Client": {
        "_sync/client.py": ["Wardrik"],
        "_sync/agent.py": ["Agent"],
        "_sync/events.py": ["EventStream", "ChangeStream"],
    },
    "Async client": {
        "_async/client.py": ["AsyncWardrik"],
        "_async/agent.py": ["AsyncAgent"],
        "_async/events.py": ["AsyncEventStream", "AsyncChangeStream"],
    },
    "Timelines": {"_timeline.py": ["TimelinePageParams"]},
    "Replies, tools and chat": {
        "_reply.py": ["CompletedReply", "WaitingReply", "FailedReply", "CancelledReply"],
        "_tools.py": ["ToolContext"],
        "_handler.py": ["Handler"],
        "_chat.py": ["UIMessage"],
    },
    "Errors": {"_error.py": ["WardrikError"]},
}
OPERATIONS = "_sync/operations.py"


@dataclass(frozen=True)
class Page:
    """A class or a type, and the part of the reference that lists it."""

    group: str
    folder: str
    node: ast.ClassDef | ast.AnnAssign
    docstring: str

    @property
    def name(self) -> str:
        return self.node.name if isinstance(self.node, ast.ClassDef) else self.node.target.id

    @property
    def url(self) -> str:
        return f"{URL}/{self.folder}/{self.name.lower()}/"

    @property
    def link(self) -> str:
        return f"[`{self.name}`]({self.url})"


def main() -> None:
    pages = [*read_classes(), *read_operations(), *read_errors(), *read_types()]
    links = {page.name: page.link for page in pages}

    shutil.rmtree(OUT, ignore_errors=True)
    write("readme", "Python SDK", re.sub(r"^# .*\n+", "", (SDK / "README.md").read_text()))
    write("globals", "Python SDK reference", render_index(pages))
    write("ai", "wardrik.ai", render_module(parse("ai.py"), links))
    for page in pages:
        write(f"{page.folder}/{page.name}", page.name, render_page(page, links))
    print(f"Wrote {len(pages) + 3} pages to {OUT.relative_to(DOCS)}")


def write(path: str, title: str, body: str) -> None:
    file = OUT / f"{path}.md"
    file.parent.mkdir(parents=True, exist_ok=True)
    head = f"---\neditUrl: false\nnext: false\nprev: false\ntitle: {json.dumps(title)}\n---\n\n"
    file.write_text(head + body.strip() + "\n")


def parse(path: str) -> ast.Module:
    return ast.parse((SOURCE / path).read_text())


def read_classes() -> list[Page]:
    pages = []
    for group, files in CLASSES.items():
        for path, names in files.items():
            found = {n.name: n for n in parse(path).body if isinstance(n, ast.ClassDef)}
            pages += [build_class_page(group, found[name]) for name in names]
    return pages


def read_operations() -> list[Page]:
    classes = [node for node in parse(OPERATIONS).body if isinstance(node, ast.ClassDef)]
    return [build_class_page("Operations", node) for node in classes]


def read_errors() -> list[Page]:
    classes = [node for node in parse("_errors.py").body if isinstance(node, ast.ClassDef)]
    return [build_class_page("Errors", node) for node in classes]


def build_class_page(group: str, node: ast.ClassDef) -> Page:
    return Page(group, "classes", node, ast.get_docstring(node) or "")


def read_types() -> list[Page]:
    pages = []
    for path in ("_reply.py", "types.py"):
        for node, docstring in read_documented(parse(path).body):
            if isinstance(node, ast.ClassDef) and path == "types.py":
                pages.append(Page("Types", "types", node, ast.get_docstring(node) or ""))
            elif isinstance(node, ast.AnnAssign) and ast.unparse(node.annotation) == "TypeAlias":
                pages.append(Page("Types", "types", node, docstring))
    return pages


def read_documented(body: list[ast.stmt]) -> list[tuple[ast.stmt, str]]:
    """Return each statement with the string literal that follows it."""
    following = [*body[1:], None]
    return [(node, read_string(after)) for node, after in zip(body, following, strict=True)]


def read_string(node: ast.stmt | None) -> str:
    match node:
        case ast.Expr(value=ast.Constant(value=str(text))):
            return textwrap.dedent(text)
    return ""


def render_module(module: ast.Module, links: dict[str, str]) -> str:
    """Return a page of a module's functions, each with the signatures of its overloads."""
    found: dict[str, list[ast.FunctionDef]] = {}
    for node in module.body:
        if isinstance(node, ast.FunctionDef):
            found.setdefault(node.name, []).append(node)
    constants = [
        describe(ast.unparse(node.targets[0]), "`dict[str, str]`", docstring)
        for node, docstring in read_documented(module.body)
        if isinstance(node, ast.Assign) and docstring
    ]
    return join(
        render_docstring(ast.get_docstring(module) or ""),
        "## Functions",
        *(render_function(name, nodes, links) for name, nodes in found.items()),
        "## Constants\n\n" + "\n".join(constants),
    )


def render_function(name: str, nodes: list[ast.FunctionDef], links: dict[str, str]) -> str:
    *overloads, function = nodes
    signatures = "\n\n".join(format_signature(name, each, skip=0) for each in overloads)
    return join(
        f"### {name}()",
        f"```python\n{signatures}\n```",
        render_docstring(ast.get_docstring(function) or ""),
        render_uses(function, links),
    )


def render_index(pages: list[Page]) -> str:
    groups: dict[str, list[Page]] = {}
    for page in pages:
        groups.setdefault(page.group, []).append(page)
    intro = (
        "Import the client, the replies, the errors and `ToolContext` from `wardrik`, and the "
        "types from `wardrik.types`. The operations are on the client, such as `wardrik.agents`. "
        "`AsyncWardrik` has the same operations, and you await them.\n\n"
        "`new_conversation_id()` returns an ID for a new conversation. "
        f"[`wardrik.ai`]({URL}/ai/) connects an agent to the AI SDK's `useChat`."
    )
    lists = [
        f"## {group}\n\n" + "\n".join(f"- {page.link}" for page in listed)
        for group, listed in groups.items()
    ]
    return "\n\n".join([intro, *lists])


def render_page(page: Page, links: dict[str, str]) -> str:
    others = {name: link for name, link in links.items() if name != page.name}
    if isinstance(page.node, ast.AnnAssign):
        alias = f"```python\n{page.name} = {format_union(page.node.value)}\n```"
        used = [link for name, link in others.items() if name in read_names(page.node.value)]
        uses = "\n".join(["## Uses", "", *(f"- {link}" for link in used)]) if used else ""
        return join(render_docstring(page.docstring), alias, uses)

    fields = render_fields(page.node, others)
    return join(
        render_docstring(page.docstring),
        render_bases(page.node, others),
        f"## Fields\n\n{fields}" if fields else "",
        render_methods(page.node, others),
    )


def join(*parts: str) -> str:
    return "\n\n".join(part for part in parts if part)


def format_union(value: ast.expr) -> str:
    text = ast.unparse(value)
    if len(text) < 80:
        return text
    return "(\n    " + "\n    | ".join(split_union(value)) + "\n)"


def split_union(value: ast.expr) -> list[str]:
    match value:
        case ast.BinOp(left=left, op=ast.BitOr(), right=right):
            return [*split_union(left), ast.unparse(right)]
    return [ast.unparse(value)]


def read_names(value: ast.AST) -> set[str]:
    return {node.id for node in ast.walk(value) if isinstance(node, ast.Name)}


def render_bases(node: ast.ClassDef, links: dict[str, str]) -> str:
    bases = [ast.unparse(base) for base in node.bases]
    known = [links[base] for base in bases if base in links]
    if known:
        return f"Extends {' and '.join(known)}."
    if node.name.startswith("Async") and any("Operations" in base for base in bases):
        [name] = [base.removeprefix("Async") for base in bases if "Operations" in base]
        return f"Has every method of {links[name]}. Await each one that makes a request."
    return ""


def render_fields(node: ast.ClassDef, links: dict[str, str]) -> str:
    lines = [
        render_field(field, docstring, links)
        for field, docstring in read_documented(node.body)
        if isinstance(field, ast.AnnAssign) and not field.target.id.startswith("_")
    ]
    lines += [
        render_property(method, links)
        for method in node.body
        if isinstance(method, ast.FunctionDef) and is_property(method)
    ]
    return "\n".join(lines)


def render_field(field: ast.AnnAssign, docstring: str, links: dict[str, str]) -> str:
    annotation = ast.unparse(field.annotation)
    optional = re.fullmatch(r"NotRequired\[(.*)\]", annotation)
    kind = link_names(optional[1] if optional else annotation, links)
    return describe(field.target.id, kind + (", optional" if optional else ""), docstring)


def render_property(method: ast.FunctionDef, links: dict[str, str]) -> str:
    return describe(
        method.name, link_names(ast.unparse(method.returns), links), ast.get_docstring(method) or ""
    )


def describe(name: str, kind: str, docstring: str) -> str:
    text = " ".join(docstring.split())
    return f"- `{name}` ({kind})" + (f": {escape(text)}" if text else "")


def link_names(annotation: str, links: dict[str, str]) -> str:
    """Return the annotation as code, with a link for each type that has a page."""
    annotation = annotation.replace("types.", "").replace("builtins.", "")
    parts = re.split(r"([A-Za-z_]\w*)", annotation)
    merged = [""]
    for part in parts:
        if part in links:
            merged += [links[part], ""]
        else:
            merged[-1] += part
    return "".join(part if part in links.values() else wrap_code(part) for part in merged)


def wrap_code(text: str) -> str:
    return f"`{text}`" if text.strip() else text


def is_property(method: ast.FunctionDef) -> bool:
    return any(ast.unparse(each) == "property" for each in method.decorator_list)


def render_methods(node: ast.ClassDef, links: dict[str, str]) -> str:
    methods = [
        method
        for method in node.body
        if isinstance(method, ast.FunctionDef | ast.AsyncFunctionDef)
        and (not method.name.startswith("_") or is_public_init(node, method))
        and not is_property(method)
    ]
    if not methods:
        return ""
    return "## Methods\n\n" + "\n\n".join(render_method(node, method, links) for method in methods)


def is_public_init(node: ast.ClassDef, method: ast.FunctionDef | ast.AsyncFunctionDef) -> bool:
    return method.name == "__init__" and node.name in ("Wardrik", "AsyncWardrik")


def render_method(
    node: ast.ClassDef, method: ast.FunctionDef | ast.AsyncFunctionDef, links: dict[str, str]
) -> str:
    name = node.name if method.name == "__init__" else method.name
    return join(
        f"### {name}()",
        f"```python\n{format_signature(name, method)}\n```",
        render_docstring(ast.get_docstring(method) or ""),
        render_uses(method, links),
    )


def render_uses(method: ast.FunctionDef | ast.AsyncFunctionDef, links: dict[str, str]) -> str:
    """Say which type has the method's keywords, and which it returns."""
    keywords = method.args.kwarg.annotation if method.args.kwarg else None
    takes = read_links(keywords, links)
    returns = read_links(method.returns, links)
    return join(
        f"Takes the fields of {takes} as keywords." if takes else "",
        f"Returns: {returns}." if returns else "",
    )


def read_links(annotation: ast.expr | None, links: dict[str, str]) -> str:
    if annotation is None:
        return ""
    names = {node.attr for node in ast.walk(annotation) if isinstance(node, ast.Attribute)}
    return ", ".join(
        links[name] for name in sorted(names | read_names(annotation)) if name in links
    )


def format_signature(
    name: str, method: ast.FunctionDef | ast.AsyncFunctionDef, skip: int = 1
) -> str:
    arguments = method.args
    named = [*arguments.posonlyargs, *arguments.args]
    defaults = [None] * (len(named) - len(arguments.defaults)) + arguments.defaults
    shown = [format_argument(*pair) for pair in list(zip(named, defaults, strict=True))[skip:]]
    if arguments.kwonlyargs:
        shown.append("*")
        shown += map(format_argument, arguments.kwonlyargs, arguments.kw_defaults)
    if arguments.kwarg:
        shown.append("**" + format_argument(arguments.kwarg, None))

    prefix = "async " if isinstance(method, ast.AsyncFunctionDef) else ""
    returns = "" if method.name == "__init__" else f" -> {ast.unparse(method.returns)}"
    returns = returns.replace("types.", "").replace("builtins.", "")
    line = f"{prefix}{name}({', '.join(shown)}){returns}"
    if len(line) <= 88:
        return line
    return f"{prefix}{name}(\n" + "".join(f"    {each},\n" for each in shown) + f"){returns}"


def format_argument(argument: ast.arg, default: ast.expr | None) -> str:
    annotation = f": {ast.unparse(argument.annotation)}" if argument.annotation else ""
    annotation = annotation.replace("types.", "").replace("builtins.", "")
    return f"{argument.arg}{annotation}" + (f" = {ast.unparse(default)}" if default else "")


def render_docstring(docstring: str) -> str:
    """Return the docstring as Markdown: each indented block is Python."""
    blocks = re.split(r"\n\n(?=    )|(?<=\S)\n\n(?=\S)", docstring)
    return "\n\n".join(render_block(block) for block in join_code(blocks))


def join_code(blocks: list[str]) -> list[str]:
    joined: list[str] = []
    for block in blocks:
        if joined and block.startswith("    ") and joined[-1].startswith("    "):
            joined[-1] += "\n\n" + block
        else:
            joined.append(block)
    return joined


def render_block(block: str) -> str:
    if block.startswith("    "):
        return f"```python\n{textwrap.dedent(block)}\n```"
    return escape(block)


def escape(text: str) -> str:
    """Escape what Markdown reads as HTML, outside of code."""
    parts = re.split(r"(`[^`]*`)", text)
    return "".join(part if part.startswith("`") else part.replace("<", "&lt;") for part in parts)


if __name__ == "__main__":
    main()
