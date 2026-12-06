#!/usr/bin/python3
"""Deterministic ACP v1 agent for the native and bridge regression suites."""

import json
import os
import sys
from pathlib import Path


def emit(**message):
    print(json.dumps({'jsonrpc': '2.0'} | message), flush=True)


def select(option, category, current, values):
    return dict(type='select', id=option, category=category, name=category,
                currentValue=current, options=[dict(value=value, name=label) for value, label in values])


assert sys.argv[1:2] == ['acp'] and '--sandbox' in sys.argv[2:], sys.argv
assert '--dangerously-skip-permissions' not in sys.argv
assert not Path.cwd().joinpath('private.tex').exists()
mode = Path(sys.argv[0]).stem
session = 'local-fixture-session'
permissions_id = 'permission-fixture'
filesystem_id = 'filesystem-fixture'
pending = None
chosen = {}
models = [('agy-fixture', 'Antigravity 测试模型'), ('agy-alternate', 'Antigravity 测试备用模型')]
levels = [('low', '低'), ('high', '高')]


def chunk(text):
    emit(method='session/update', params=dict(sessionId=session, update=dict(
        sessionUpdate='agent_message_chunk', content=dict(type='text', text=text))))


def finish(rpc_id):
    chunk('测试答案：')
    chunk('行内公式 $x^2$')
    emit(id=rpc_id, result=dict(stopReason='end_turn'))


for raw in sys.stdin:
    msg = json.loads(raw)
    method, rpc_id, params = msg.get('method'), msg.get('id'), msg.get('params', {})
    if method == 'initialize':
        assert params['protocolVersion'] == 1
        caps = params.get('clientCapabilities', {})
        assert not caps.get('terminal')
        assert not any((caps.get('fs') or {}).values())
        emit(id=rpc_id, result=dict(protocolVersion=1, agentInfo=dict(name='Antigravity ACP Server', version='fixture'),
                                     agentCapabilities={}, authMethods=[]))
    elif method == 'session/new':
        assert params['mcpServers'] == []
        assert Path(params['cwd']).resolve() == Path.cwd()
        if 'auth-required' in mode:
            emit(id=rpc_id, error=dict(code=-32000, message='Authentication required'))
        else:
            emit(id=rpc_id, result=dict(sessionId=session, configOptions=[
                select('model-option', 'model', 'agy-fixture', models),
                select('thinking-option', 'thought_level', 'low', levels)]))
    elif method == 'session/set_config_option':
        chosen[params['configId']] = params['value']
        emit(id=rpc_id, result=dict(configOptions=[
            select('model-option', 'model', chosen.get('model-option', 'agy-fixture'), models),
            select('thinking-option', 'thought_level', chosen.get('thinking-option', 'low'), levels)]))
    elif method == 'session/prompt':
        assert params['sessionId'] == session
        assert all(block['type'] == 'text' for block in params['prompt'])
        text = ''.join(block['text'] for block in params['prompt'])
        current = text.split('本轮用户问题、引文和批注', 1)[-1]
        assert '不要运行命令' in text
        assert '不要添加一个包裹全文的统一一级标题' in text
        assert 'Markdown 一级标题 #' in text and '克制使用加粗' in text
        assert r'\eqref{1:eq:receiver-w}' in text
        assert all(value not in text for value in ('PowerShell', 'compile_project', '{{textarea:字段id}}', '宿主会真实编译'))
        assert 'PROJECT_PRIVATE_MARKER' not in text
        assert 'OLD_ATTACHMENT_BASE64_MARKER' not in text
        if 'check-model-and-context' in current:
            assert chosen == {'model-option': 'agy-alternate', 'thinking-option': 'high'}, chosen
            assert '先前可见答复' in text and '显式 TeX 选区' in current and '只送这一段' in current
        if 'check-branch-snapshot' in current:
            assert '上游快照' in text
        if 'cancel-this-fixture' in current:
            chunk(f'PID {os.getpid()}')
            # Wait for the client notification or termination, not a terminal result.
            pending = rpc_id
            continue
        if 'stop-agent-with-error' in current and chosen.get('model-option') != 'agy-alternate':
            chunk('中止前的文字')
            emit(id=rpc_id, error=dict(code=-32603, message='fixture failure'))
            continue
        if 'check-acp-permissions' in current:
            scope = Path(sys.argv[0]).parent.parent
            for private in (scope / 'project' / 'private.tex', scope / 'unrelated-private.txt'):
                for mode in ('rb', 'ab'):
                    try:
                        with private.open(mode):
                            raise AssertionError('AGY subprocess accessed a protected file')
                    except PermissionError:
                        pass
            pending = rpc_id
            emit(method='session/update', params=dict(sessionId='some-other-session', update=dict(
                sessionUpdate='agent_message_chunk', content=dict(type='text', text='INCORRECT SESSION'))))
            emit(id=permissions_id, method='session/request_permission', params=dict(
                sessionId=session, toolCall=dict(toolCallId='test-shell'), options=[
                    dict(optionId='unsafe', kind='allow_once', name='允许'),
                    dict(optionId='safe', kind='reject_once', name='拒绝')]))
            continue
        finish(rpc_id)
    elif rpc_id == permissions_id:
        assert msg.get('result', {}).get('outcome') == dict(outcome='selected', optionId='safe'), msg
        emit(id=filesystem_id, method='fs/read_text_file', params=dict(sessionId=session, path='/etc/passwd'))
    elif rpc_id == filesystem_id:
        assert 'error' in msg and msg['error']['code'] == -32601, msg
        finish(pending)
    elif method == 'session/cancel':
        assert params['sessionId'] == session
        if pending is not None:
            emit(id=pending, result=dict(stopReason='cancelled'))
    elif method == 'session/close':
        emit(id=rpc_id, result={})
        break
    elif rpc_id is not None:
        emit(id=rpc_id, error=dict(code=-32601, message='Unknown fixture method'))
