"""Read-only check using the official MCP client. Never prints project information."""
import argparse
import asyncio
import json
import os
from pathlib import Path
import sys
import mcp
from mcp.client.stdio import stdio_client, StdioServerParameters

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT/'engine'))
from assistant_contract import TOOLS


async def run(options):
    root = Path(options.path).resolve()
    if root.is_dir():
        if (root/'plugins'/'vidi-studio').is_dir():
            root = root/'plugins'/'vidi-studio'
        launch = json.loads((root/'mcp.json').read_text())['mcpServers']['vidistudio']
        if launch['command'] not in ('./server/vidistudio-mcp', './server/vidistudio-mcp.exe') or launch.get('args') != []:
            raise ValueError('The host requires a contained relative executable path.')
        command = (root/launch['command']).resolve()
        if os.name == 'nt' and command.name == 'vidistudio-mcp' and command.with_suffix('.exe').is_file():
            command = command.with_suffix('.exe').resolve()
        if not command.is_relative_to(root) or command.name not in ('vidistudio-mcp','vidistudio-mcp.exe'):
            raise ValueError('Unexpected server path')
    else:
        command = root
        root = command.parent
    params = StdioServerParameters(command=str(command), args=[], cwd=str(root))
    changes = asyncio.Event()

    async def handler(message):
        if isinstance(getattr(message,'root',None), mcp.types.ToolListChangedNotification):
            changes.set()

    async with stdio_client(params) as streams, mcp.ClientSession(*streams, message_handler=handler) as client:
        init = await client.initialize()
        if (root/'assets/server-Transparent.png').is_file():
            import base64
            expected = base64.b64encode((root/'assets/server-Transparent.png').read_bytes()).decode('ascii')
            assert init.serverInfo.icons and init.serverInfo.icons[0].src == 'data:image/png;base64,' + expected
            print('Verified transparent MCP server icon.')
        assert init.capabilities.tools.listChanged, 'Missing dynamic tool-list support'
        async def check():
            info = json.loads((await client.read_resource('vidistudio://connection/status')).contents[0].text)
            tools = {tool.name for tool in (await client.list_tools()).tools}
            expected = set(TOOLS) if info['available'] else set()
            assert tools == expected, tools ^ expected
            if not tools:
                stale = await client.call_tool('get_connection_status', {})
                assert stale.isError, 'Cached calls must fail when the app is unavailable.'
            print('State',info['state'],'app',info['app_version'],'MCP',info['version'],'tools',len(tools),flush=True)
            if options.expect and info['state'] != options.expect:
                raise RuntimeError('Expected '+options.expect)
            return info
        info = await check()
        if options.model_docs:
            result = await client.call_tool('check_openai_media_models', {'refresh': True})
            assert not result.isError, result.content
            data = result.structuredContent
            assert data['verified_count'] and not data['cached']
            print('Public cards verified:', data['verified_count'], 'unverified:', data['unverified'])
            for row in data['models']:
                assert row['audio_input'] and (row['video_input'] or row['video_read'])
                print(row['model_id'], 'direct video:', row['video_input'], 'video_read:', row['video_read'])
            again = await client.call_tool('check_openai_media_models', {'input_type':'direct_both'})
            assert not again.isError and again.structuredContent['cached']
            assert again.structuredContent['models'] == [m for m in data['models'] if m['video_input']]
        if options.list_check:
            # Exercise the library consent separately without returning real names.
            result = await client.call_tool('list_projects',{'limit':1, 'offset':1000000})
            if result.isError:
                print('List request rejected',flush=True)
                assert options.list_check == 'deny'
            else:
                assert options.list_check == 'allow' and result.structuredContent['projects'] == []
                print('List approval and empty page verified.',flush=True)
        if options.context:
            assert info['editor_open']
            result = await client.call_tool('get_active_project_context',{})
            assert not result.isError and result.structuredContent.get('project_id')
            print('Approved context received.',flush=True)
        if options.watch:
            options.expect = None
            for _ in range(options.watch):
                await asyncio.wait_for(changes.wait(), timeout=140)
                changes.clear()
                await check()


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('path', help='Extracted plugin, marketplace or local server executable')
    parser.add_argument('--expect', choices=['not_installed','closed','disabled','incompatible','unavailable','library','editor','unsupported_project'])
    parser.add_argument('--model-docs', action='store_true', help='Test public documentation lookup, cache and direct inputs.')
    parser.add_argument('--list-check', choices=['allow','deny'])
    parser.add_argument('--context',action='store_true')
    parser.add_argument('--watch',type=int,help='Number of app connection or disconnection events to verify')
    asyncio.run(run(parser.parse_args()))
