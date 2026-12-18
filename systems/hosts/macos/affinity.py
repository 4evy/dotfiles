#!/usr/bin/env nix
#! nix shell nixpkgs#python315 nixpkgs#uv --command uv run --no-project --script
# /// script
# requires-python = "==3.15.*"
# dependencies = ["anyio", "jsonschema", "mcp"]
# ///

"""Connect to Affinity only when a discovery or tool request needs it"""

import json
from contextlib import asynccontextmanager

import anyio
import jsonschema
from mcp import ClientSession, types
from mcp.client.sse import sse_client
from mcp.server import Server
from mcp.server.stdio import stdio_server

TOOLS = [
    types.Tool(
        name="list_tools",
        description="Discover Affinity tools and input schemas on demand",
        input_schema={
            "type": "object",
            "properties": {},
            "additionalProperties": False,
        },
        annotations=types.ToolAnnotations(read_only_hint=True),
    ),
    types.Tool(
        name="call_tool",
        description="Call an Affinity tool discovered through list_tools",
        input_schema={
            "type": "object",
            "properties": {
                "name": {"type": "string"},
                "arguments": {"type": "object"},
            },
            "required": ["name"],
            "additionalProperties": False,
        },
    ),
]


@asynccontextmanager
async def affinity_session():
    initialized = False
    try:
        # Leave time for cleanup before Codex's default 60-second tool deadline
        with anyio.fail_after(55):
            async with (
                sse_client("http://localhost:6767/sse", timeout=5) as streams,
                ClientSession(*streams, read_timeout_seconds=45) as session,
            ):
                with anyio.fail_after(5):
                    await session.initialize()
                initialized = True
                yield session
    except Exception as error:
        if initialized:
            raise RuntimeError(
                "The Affinity request failed. Its outcome may be unknown. "
                "Check the document before repeating an editing action."
            ) from error
        raise RuntimeError(
            "Affinity is unavailable. Open Affinity with its MCP server enabled, "
            "then retry this tool."
        ) from error


async def list_tools(_ctx, _params):
    return types.ListToolsResult(tools=TOOLS)


def tool_error(message):
    return types.CallToolResult(
        content=[types.TextContent(type="text", text=message)], is_error=True
    )


async def call_tool(_ctx, params):
    # SDK 2 leaves input validation and tool errors to low-level handlers
    tool = next((tool for tool in TOOLS if tool.name == params.name), None)
    if tool is None:
        return tool_error(f"Unknown bridge tool: {params.name}")
    arguments = params.arguments or {}
    try:
        jsonschema.validate(arguments, tool.input_schema)
    except jsonschema.ValidationError as error:
        return tool_error(f"Input validation error: {error.message}")
    try:
        return await forward_tool(params.name, arguments)
    except RuntimeError as error:
        return tool_error(str(error))


async def forward_tool(name, arguments):
    async with affinity_session() as session:
        if name == "call_tool":
            return await session.call_tool(
                arguments["name"], arguments.get("arguments", {})
            )
        tools = []
        cursor = None
        while True:
            page = await session.list_tools(
                params=types.PaginatedRequestParams(cursor=cursor)
                if cursor is not None
                else None
            )
            tools.extend(
                tool.model_dump(mode="json", by_alias=True, exclude_none=True)
                for tool in page.tools
            )
            cursor = page.next_cursor
            if cursor is None:
                break
        return types.CallToolResult(
            content=[types.TextContent(type="text", text=json.dumps({"tools": tools}))]
        )


async def main():
    server = Server(
        "affinity",
        instructions=(
            "Use list_tools to discover Affinity's tools and their input schemas, "
            "then call_tool to invoke one. Affinity must be open with MCP enabled "
            "when using these tools. Each request connects on demand."
        ),
        on_list_tools=list_tools,
        on_call_tool=call_tool,
    )
    async with stdio_server() as (read_stream, write_stream):
        await server.run(
            read_stream, write_stream, server.create_initialization_options()
        )


if __name__ == "__main__":
    anyio.run(main)
