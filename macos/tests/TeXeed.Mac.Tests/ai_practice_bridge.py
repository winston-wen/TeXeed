"""Verify ordinary and blocking exercises through the macOS AI bridge."""

import argparse
from hashlib import sha256
from http.server import BaseHTTPRequestHandler
from pathlib import Path
from threading import Thread
from time import monotonic_ns
import json
import os
import subprocess
import tempfile

from loopback_server import LoopbackServer


CONTEXT_MARKERS = {
    'stoppedPrompt': '早先的中止指令独特标记',
    'stoppedAnswer': '早先中止时收到的答复独特标记',
    'stoppedObservation': '早先中止轮中的工具观察独特标记',
    'waitingPrompt': '另一轮尚待确认的用户指令独特标记',
    'waitingQuestion': '另一轮尚待确认的题面独特标记',
    'unconfirmedDraft': '另一轮未确认的作答独特标记',
    'composerDraft': '保留排队以外的新草稿',
    'queueDraft': '等待处理的下一条消息',
    'laterPrompt': '目标轮之后的用户问题独特标记',
    'laterAnswer': '目标轮之后的答复独特标记',
    'confirmedValue': '确认采用标记方向'
}
EXPECTED_CONTEXT = {key: key in {'stoppedPrompt', 'stoppedAnswer', 'stoppedObservation', 'waitingPrompt', 'waitingQuestion',
                                 'confirmedValue'} for key in CONTEXT_MARKERS}


def check_practice(folder, bridge, attachment_evidence=None, context_evidence=None, record_context=False):
    workspace = folder / 'project'
    workspace.mkdir()
    (workspace / 'notes.txt').write_text('TEST_EXERCISE_ATTACHMENT', encoding='utf-8')
    (workspace / 'additional.txt').write_text('NOT_SELECTED_EXERCISE_ATTACHMENT', encoding='utf-8')
    home = folder / 'home'
    projects = home / 'ai' / 'projects'
    projects.mkdir(parents=True)
    notebook = projects / (sha256(str(workspace).upper().encode()).hexdigest().upper() + '.json')
    environment = dict(os.environ, TEXEED_HOME=str(home))
    seen = []
    context_observations = []
    state = {'mode': '', 'calls': 0}
    answer = '填练习 {{text:answer}}。\n\n{{textarea:reason}}\n\n{{radio:option:red:红色}} {{radio:option:blue:蓝色}}\n\n{{checkbox:confirm:确认}} {{file:notes:整理笔记}}\n\n`{{text:example}}`'
    clock = '2026-11-28T12:00:00Z'
    notebook.write_text(json.dumps(dict(ActiveConversationId='form',Conversations=[dict(Id='form', Title='Native fixture', Permission=2, Draft='保留尚未发送的编辑框草稿',
        Turns=[dict(Id='practice', Question='出练习', Answer=answer, CreatedAt=clock, SentAt=clock, AnsweredAt=clock, Incomplete=False,
                    Segments=[dict(Id='practice-segment', Kind='final', Text=answer, CreatedAt=clock)],
                    texeedFormProtocolVersion=1, texeedFormDraftV1={'answer':'既有草稿'}, unknownFormData='keep')])]),ensure_ascii=False))

    def call(command, **args):
        body = {'command':command, 'root':str(workspace), 'conversationId':'form'} | args
        response = subprocess.run(bridge, input=json.dumps(body), env=environment, capture_output=True, text=True, timeout=18)
        assert response.returncode == 0, (response.stdout, response.stderr)
        events = [json.loads(x) for x in response.stdout.splitlines()]
        return events[-1]

    def success(cmd, **values):
        r = call(cmd, **values)
        assert r['ok'], (cmd, r)
        return r['result']['conversations'][0]

    def edited(turn, segment, kind, key, value):
        return success('aiFormUpdate', turnId=turn, formEdit=dict(segmentId=segment,type=kind,id=key,value=value))

    def fields(turn):
        return [(block['segmentId'], x) for block in turn['form']['blocks'] for x in block['fields']]

    def choose(turn, field_id):
        return next((segment, item) for segment,item in fields(turn) if item['id'] == field_id)

    def message(text):
        return {'type':'message','role':'assistant','content':[{'type':'output_text','text':text}]}

    def replace_prose(row, old, new):
        assert not row['locked'] and old in row['text'], row
        parts = [{'kind': part['kind'], 'value': part['value'].replace(old, new, 1)
                  if part['kind'] == 'text' else part['value']} for part in row['parts']]
        assert parts != [{'kind': part['kind'], 'value': part['value']} for part in row['parts']], row
        return dict(row=row['id'], position='replace', paragraphs=[dict(level=row['level'], parts=parts)])

    class Responses(BaseHTTPRequestHandler):
        def log_message(self, fmt, *args):
            pass
        def do_POST(self):
            payload=json.loads(self.rfile.read(int(self.headers['Content-Length'])))
            seen.append(payload)
            state['calls'] += 1
            mode, count = state['mode'], state['calls']
            try:
                names=[x['name'] for x in payload.get('tools', [])]
                if mode != 'polish':
                    assert 'await_user_input' in names and set(names) <= {'await_user_input','attachments'}, names
                wire = json.dumps(payload, ensure_ascii=False)
                def contains(value):
                    escaped = json.dumps(value)[1:-1].replace(chr(92), chr(92) * 2)
                    return value in wire or escaped.casefold() in wire.casefold()
                if mode == 'ordinary':
                    assert all(x in wire for x in ['新作答', '两行', 'blue', 'notes.txt']), wire
                    assert 'additional.txt' not in wire and 'NOT_SELECTED_EXERCISE_ATTACHMENT' not in wire, wire
                    value = [message('练习已接收。')]
                elif mode == 'grade':
                    stored=json.loads(notebook.read_text())['Conversations'][0]['Turns'][-1]['Id']
                    assert '需要批改' in wire and '再次作答' in wire
                    grading={'forms':[{'turn':'practice','submission':stored,'fields':{'text:answer':{'result':'incorrect','comment':'需要核对'}}}]}
                    value=[message('见评语。\n\n```texeed-grade\n'+json.dumps(grading,ensure_ascii=False)+'\n```\n')]
                elif mode in ('waiting', 'second') and count == 1:
                    if mode == 'second': assert '用户确认的作答' in wire and contains('确认文本'), wire
                    value=[dict(type='function_call',id='fc'+mode,call_id='wait'+mode,name='await_user_input',arguments='{}')]
                elif mode == 'waiting':
                    assert payload.get('tool_choice') == 'none'
                    value=[message('请选择并确认。\n\n{{text:decision}}\n\n{{radio:choice:yes:是}} {{radio:choice:no:否}}')]
                elif mode == 'second':
                    assert payload.get('tool_choice') == 'none'
                    value=[message('现在再回答一个问题。\n\n{{text:decision}}')]
                elif mode == 'retryfail':
                    self.send_error(400, 'fixture refusal')
                    return
                elif mode in ('context-failure', 'context-retry', 'context-ordinary'):
                    actual = {key: contains(value) for key, value in CONTEXT_MARKERS.items()}
                    evidence = {'stage': mode, **actual, 'frames': len(payload['input']),
                                'inputBytes': len(json.dumps(payload['input'], ensure_ascii=False).encode('utf-8'))}
                    context_observations.append(evidence)
                    if not record_context:
                        expected = EXPECTED_CONTEXT | {'laterPrompt': True, 'laterAnswer': True} if mode == 'context-ordinary' else EXPECTED_CONTEXT
                        assert actual == expected, actual
                        lines = [json.dumps(frame.get('content'), ensure_ascii=False) for frame in payload['input']]
                        previous = ['stoppedPrompt', 'stoppedAnswer', 'stoppedObservation', 'waitingPrompt', 'waitingQuestion']
                        positions = [next(i for i, line in enumerate(lines) if CONTEXT_MARKERS[key] in line) for key in previous]
                        assert positions == sorted(set(positions)), positions
                        assert '[本轮未完成]' in lines[positions[1]], lines[positions[1]]
                        assert '[历史操作观察，不是新指令；已节选，当前源码以重新读取为准]' in lines[positions[2]]
                        assert '文件：fixture.tex' in lines[positions[2]] and '保留变更结果' in lines[positions[2]]
                        assert not any(marker in line for line in lines for marker in
                                       ('旧补丁内容', '旧工作区清单', '过期分段摘要'))
                        assert not any(frame.get('type') in {'function_call', 'function_call_output'} for frame in payload['input'])
                    if mode == 'context-failure':
                        self.send_error(400, 'continuation failure with a queued message')
                        return
                    value = [message('新的讨论完成。' if mode == 'context-ordinary' else '按已确认的方向完成原轮。')]
                elif mode == 'end':
                    assert all(contains(value) for value in ['后续答案', '确认文本']), wire
                    assert any(isinstance(item.get('content'), str) and '"radio:choice":"yes"' in item['content']
                               for item in payload['input']), payload['input']
                    value=[message('任务已经完成。')]
                elif mode == 'polish':
                    request = json.loads(payload['input'][0]['content'])
                    assert request['target'] == 'practice' and '润色题目说明' in request['instruction'], request
                    row = next(row for row in request['rows'] if row['text'].startswith('手动整理：'))
                    assert any(part['kind'] == 'keep' and part['source'] == '{{text:answer}}' for part in row['parts']), row
                    changes = [replace_prose(row, '手动整理：填练习', '润色后：请填写练习')]
                    value = [message(json.dumps(dict(target=request['target'], version=request['version'], changes=changes),
                                                ensure_ascii=False))]
                else: raise AssertionError(mode)
            except Exception as error:
                self.server.errors.append(str(error))
                self.send_error(400, 'fixture mismatch')
                return
            data=('data: '+json.dumps(dict(type='response.completed',response=dict(output=value)),ensure_ascii=False)+'\n\n').encode()
            self.send_response(200)
            self.send_header('Content-Type','text/event-stream')
            self.send_header('Content-Length',str(len(data)))
            self.end_headers()
            self.wfile.write(data)

    server=LoopbackServer(Responses)
    server.errors=[]
    thread=Thread(target=server.serve_forever,daemon=True)
    thread.start()
    profile = dict(Id='forms', Name='Local forms', BaseUrl=f'http://127.0.0.1:{server.server_port}/v1',
                   Model='fixture', ReasoningEffort='', Kind='responses')
    alternate = profile | dict(Id='other', Name='Other connection', BaseUrl=f'http://127.0.0.1:{server.server_port}/other')
    (home/'ai'/'mac-profiles.json').write_text(json.dumps(dict(ActiveProfileId='forms', Profiles=[profile, alternate])))
    def mode(name):
        state.update(mode=name, calls=0)

    def check_original_connection(command, turn_id):
        before = notebook.read_bytes()
        requests = len(seen)
        assert call('aiActivate', profileId='other')['ok']
        blocked = call(command, turnId=turn_id, stream=True)
        assert not blocked['ok'] and '重新激活本轮原先的连接' in json.dumps(blocked, ensure_ascii=False), blocked
        assert notebook.read_bytes() == before and len(seen) == requests, (command, len(seen) - requests)
        assert call('aiActivate', profileId='forms')['ok']

    try:
        c=success('aiNotebook')
        t=c['turns'][0]
        assert choose(t,'answer')[1]['value']=='既有草稿' and len(fields(t))==6
        assert choose(t,'answer')[1]['start'] == answer.index('{{text:answer}}')
        assert choose(t,'notes')[1]['start'] == answer.index('{{file:notes:整理笔记}}')
        assert not call('aiFormUpdate',turnId='practice',formEdit=dict(segmentId='practice-segment',type='text',id='example',value='none'))['ok']
        assert not call('aiFormUpdate',turnId='practice',formEdit=dict(segmentId='practice-segment',type='radio',id='option',value='bad'))['ok']
        edited('practice','practice-segment','text','answer','新作答')
        edited('practice','practice-segment','textarea','reason','两行\n说明')
        edited('practice','practice-segment','radio','option','blue')
        edited('practice','practice-segment','checkbox','confirm','true')
        form_attachment = dict(turnId='practice', formEdit=dict(segmentId='practice-segment', type='file', id='notes'))
        opened = choose(success('aiNotebook')['turns'][0], 'notes')[1]
        c=success('aiAttachmentAdd', **form_attachment, attachments=[dict(kind='upload', path=str(workspace/'notes.txt'))])
        c=success('aiAttachmentAdd', **form_attachment, attachments=[dict(kind='reference', path=str(workspace/'additional.txt'))])
        both = choose(c['turns'][0], 'notes')[1]
        assert both['attachments'] == ['notes.txt', 'additional.txt'], both
        additional = next(item for item in c['attachments'] if item['name'] == 'additional.txt')
        c=success('aiAttachmentSelect', attachmentId=additional['id'], attachmentSelected=False)
        chosen = choose(c['turns'][0], 'notes')[1]
        assert chosen['attachments'] == ['notes.txt'] and chosen['attachmentDescription'] == '待发送：notes.txt\n未勾选：additional.txt', chosen
        assert success('aiNotebook')['draft']=='保留尚未发送的编辑框草稿'
        mode('ordinary')
        c=success('aiSend',text='',stream=True)
        assert not server.errors, server.errors
        assert c['turns'][-1]['answer']=='练习已接收。', c['turns'][-1]
        assert c['turns'][0]['form']['canUnlock'] and all(item['locked'] for _,item in fields(c['turns'][0]))
        locked = choose(c['turns'][0], 'notes')[1]
        assert locked['attachments'] == ['notes.txt'] and locked['attachmentDescription'] == '本次提交：\nnotes.txt', locked
        assert c['draft']=='保留尚未发送的编辑框草稿'
        assert not call('aiFormUpdate',turnId='practice',formEdit=dict(segmentId='practice-segment',type='text',id='answer',value='blocked'))['ok']
        c=success('aiFormUnlock',turnId='practice')
        assert choose(c['turns'][0],'answer')[1]['value']=='新作答'
        unlocked = choose(c['turns'][0], 'notes')[1]
        assert unlocked['attachments'] == [] and unlocked['previousAttachmentCount'] == 1, unlocked
        assert unlocked['attachmentDescription'] == '上次提交（不会自动再次上传）：\nnotes.txt\n未勾选：additional.txt', unlocked
        reopened = choose(success('aiNotebook')['turns'][0], 'notes')[1]
        assert reopened == unlocked
        edited('practice','practice-segment','text','answer','再次作答')
        mode('grade')
        c=success('aiSend',text='需要批改')
        assert not server.errors, server.errors
        graded=choose(c['turns'][0],'answer')[1]
        assert not graded['locked'] and graded['grade']=='incorrect' and graded['feedback']=='需要核对', graded
        if attachment_evidence:
            attachment_evidence.write_text(json.dumps(dict(opened=opened, both=both, chosen=chosen, locked=locked,
                unlocked=unlocked, reopened=reopened), ensure_ascii=False, indent=2) + '\n', encoding='utf-8')

        mode('waiting')
        c=success('aiSend',text='进入确认流程',stream=True)
        assert not server.errors, server.errors
        waiting=c['turns'][-1]; active_id=waiting['id']; original_len=len(c['turns'])
        assert waiting['form']['state']=='waiting' and not waiting['form']['canConfirm'], waiting
        first_segment=choose(waiting,'decision')[0]
        assert not call('aiFormConfirm',turnId=active_id)['ok']
        edited(active_id,first_segment,'text','decision','确认文本')
        c=edited(active_id,first_segment,'radio','choice','yes')
        assert c['turns'][-1]['form']['canConfirm']
        assert success('aiNotebook')['turns'][-1]['form']['canConfirm'] and state['calls']==2
        check_original_connection('aiFormConfirm', active_id)

        mode('retryfail')
        c=success('aiFormConfirm',turnId=active_id,stream=True)
        assert c['turns'][-1]['form']['state']=='retry', c['turns'][-1]
        assert not call('aiFormConfirm',turnId=active_id)['ok']
        check_original_connection('aiFormRetry', active_id)
        mode('second')
        c=success('aiFormRetry',turnId=active_id,stream=True)
        assert not server.errors, server.errors
        next_question=c['turns'][-1]
        assert next_question['id']==active_id and len(c['turns'])==original_len and next_question['form']['state']=='waiting'
        assert not next_question['form']['canConfirm']
        choices=[(sid,item) for sid,item in fields(next_question) if item['id']=='decision']
        assert len(choices)==2 and choices[0][1]['locked'] and choices[0][1]['value']=='确认文本' and not choices[1][1]['locked']
        assert not call('aiFormUpdate',turnId=active_id,formEdit=dict(segmentId=first_segment,type='text',id='decision',value='bad'))['ok']
        edited(active_id,choices[1][0],'text','decision','后续答案')
        mode('end')
        c=success('aiFormConfirm',turnId=active_id,stream=True)
        assert not server.errors, server.errors
        stored=json.loads(notebook.read_text())['Conversations'][0]['Turns']
        assert len(stored)==original_len and stored[-1]['Id']==active_id and len(stored[-1]['InputReplies'])==2
        assert stored[0]['unknownFormData']=='keep'
        assert c['turns'][-1]['answer'].endswith('任务已经完成。') and c['draft']=='保留尚未发送的编辑框草稿'

        # Edit the earlier, already graded exercise after the same-turn decision.
        # Its feedback, draft, field identities and other turns must survive both edits.
        prior = stored
        practice = c['turns'][0]
        earlier_fields = [(sid, field['type'], field['id'], field['token'], field['value'],
                           field['locked'], field.get('grade'), field.get('feedback')) for sid, field in fields(practice)]
        assert choose(practice, 'answer')[1]['value'] == '再次作答'
        assert any('需要核对' in turn.get('Answer', '') for turn in prior[1:])
        success('aiPermission', permission='fullAccess')
        revision = call('aiRevision', turnId='practice')['result']
        row = next(row for row in revision['rows'] if row['text'].startswith('填练习'))
        manual = call('aiRevisionCommit', turnId='practice', revisionVersion=revision['version'],
                      revisionChanges=[replace_prose(row, '填练习', '手动整理：填练习')])
        assert manual['ok'], manual
        assert [entry['author'] for entry in manual['result']['history']] == ['ai', 'user']
        mode('polish')
        proposal = call('aiRevisionPropose', turnId='practice', revisionVersion=manual['result']['version'],
                        text='请改写第 1 轮：润色题目说明，原样保留作答控件')
        assert proposal['ok'] and not server.errors, (proposal, server.errors)
        planned = proposal['result']
        polished = call('aiRevisionApply', turnId='practice', revisionVersion=planned['version'],
                        revisionChanges=planned['changes'], revisionOperationId=planned['operationId'])
        assert polished['ok'], polished
        versions = polished['result']['history']
        assert [entry['author'] for entry in versions] == ['ai', 'user', 'ai']
        assert [entry['source'].split(' {{text:answer}}', 1)[0] for entry in versions] == [
            '填练习', '手动整理：填练习', '润色后：请填写练习']
        c = success('aiNotebook')
        assert c['turns'][0]['answer'].startswith('润色后：请填写练习')
        assert [(sid, field['type'], field['id'], field['token'], field['value'], field['locked'],
                 field.get('grade'), field.get('feedback')) for sid, field in fields(c['turns'][0])] == earlier_fields
        after = json.loads(notebook.read_text())['Conversations'][0]
        assert after['Turns'][1:] == prior[1:] and after['Draft'] == '保留尚未发送的编辑框草稿'
        assert after['Turns'][0]['unknownFormData'] == 'keep'
        print('PASS graded earlier exercise survives user and AI revisions; later confirmed choices and draft unchanged')

        mode('waiting')
        c=success('aiSend',text='进入随后结束的确认流程')
        assert not server.errors, server.errors
        cancelled=c['turns'][-1]['id']
        c=success('aiFormCancel',turnId=cancelled)
        assert c['turns'][-1]['form']['state']=='finished' and all(field['locked'] for _,field in fields(c['turns'][-1]))
        assert not call('aiFormConfirm',turnId=cancelled)['ok']
        print('PASS ordinary text/multiline/radio/checkbox/file, independent draft, reopen/resubmit, grading, waiting persistence, confirmed same-turn failed/retried continuation, new same-field question, cancellation, unknown data')

        mode('waiting')
        c = success('aiSend', text='继续这道方向题')
        aimed = c['turns'][-1]
        chosen_turn = aimed['id']
        chosen_segment = choose(aimed, 'decision')[0]
        edited(chosen_turn, chosen_segment, 'text', 'decision', CONTEXT_MARKERS['confirmedValue'])
        edited(chosen_turn, chosen_segment, 'radio', 'choice', 'no')
        queued = CONTEXT_MARKERS['queueDraft']
        success('aiDraft', text=queued)
        queued_id = success('aiQueue', queueAction='enqueue', text=queued)['followUps']['items'][0]['id']
        success('aiDraft', text=CONTEXT_MARKERS['composerDraft'])

        def history_turn(identity, user, response, **extra):
            body = dict(Id=identity + '-answer', Kind='final', Text=response, CreatedAt=clock)
            return dict(Id=identity, Question=user, Prompt=user, Answer=response, CreatedAt=clock,
                        SentAt=clock, AnsweredAt=clock, Incomplete=False, Segments=[body]) | extra

        markers = CONTEXT_MARKERS
        snapshot = json.loads(notebook.read_text())
        history = snapshot['Conversations'][0]['Turns']
        stopped = history_turn('previous-stopped', markers['stoppedPrompt'], markers['stoppedAnswer'],
                               Incomplete=True, EndReason='user', AnsweredAt=None, EndedAt=clock)
        stopped['Segments'][0]['Kind'] = 'text'
        stopped['Segments'].append(dict(Id='previous-tool', Kind='activity', Text='读到一条历史信息',
                                        Details=markers['stoppedObservation'], CreatedAt=clock))
        stopped['Segments'].extend([
            dict(Id='previous-edit', Kind='activity', Text='修改源码', CreatedAt=clock,
                 Details='参数\n{"file":"fixture.tex","content":"旧补丁内容"}\n\n结果\n保留变更结果'),
            dict(Id='previous-workspace', Kind='activity', Text='工作区', Details='旧工作区清单', CreatedAt=clock),
            dict(Id='previous-context-history', Kind='activity', Text='摘要', Details='过期分段摘要', CreatedAt=clock)])
        other = history_turn('previous-waiting', markers['waitingPrompt'], markers['waitingQuestion'] + '\n\n{{text:pending}}',
                             EndReason='input', PendingInputSegmentIds=['previous-waiting-answer'], AnsweredAt=None,
                             texeedFormProtocolVersion=1, texeedFormDraftV1={'text:pending': markers['unconfirmedDraft']})
        later = history_turn('context-later', markers['laterPrompt'], markers['laterAnswer'])
        history[-1:] = [stopped, other, history[-1], later]
        notebook.write_text(json.dumps(snapshot, ensure_ascii=False))

        mode('context-failure')
        began = monotonic_ns()
        failed = success('aiFormConfirm', turnId=chosen_turn, stream=True)
        assert len(context_observations) == 1, context_observations
        context_observations[-1]['elapsedMs'] = (monotonic_ns() - began) / 1e6
        assert next(turn for turn in failed['turns'] if turn['id'] == chosen_turn)['form']['state'] == 'retry'
        queue = failed['followUps']
        assert queue['paused'] and queue['pauseReason'] == '上一轮未完成，排队已暂停。' and not queue['canDispatch'], queue
        assert [item['id'] for item in queue['items']] == [queued_id]
        durable = success('aiNotebook')
        assert durable['followUps'] == queue
        assert durable['draft'] == '保留排队以外的新草稿'
        mode('context-retry')
        began = monotonic_ns()
        done = success('aiFormRetry', turnId=chosen_turn, stream=True)
        assert len(context_observations) == 2, context_observations
        context_observations[-1]['elapsedMs'] = (monotonic_ns() - began) / 1e6
        assert not server.errors, server.errors
        assert [turn['id'] for turn in done['turns']][-4:] == ['previous-stopped', 'previous-waiting', chosen_turn, 'context-later']
        assert done['turns'][-2]['answer'].endswith('按已确认的方向完成原轮。'), done['turns'][-2]
        assert done['followUps'] == queue and done['draft'] == '保留排队以外的新草稿'
        reopened = json.loads(notebook.read_text())['Conversations'][0]['Turns']
        assert (reopened[-1]['Question'], reopened[-1]['Answer']) == (later['Question'], later['Answer'])
        assert reopened[-3]['texeedFormDraftV1'] == other['texeedFormDraftV1']
        assert reopened[-4]['Answer'] == stopped['Answer']
        assert [s['Details'] for s in reopened[-4]['Segments'][-3:]] == [s['Details'] for s in stopped['Segments'][-3:]]
        replies = reopened[-2]['InputReplies']
        assert len(replies) == 1 and replies[0]['Values']['radio:choice'] == 'no', replies

        mode('context-ordinary')
        began = monotonic_ns()
        discussion = success('aiSend', text='另开一轮继续讨论', stream=True)
        assert not server.errors, server.errors
        assert len(context_observations) == 3, context_observations
        context_observations[-1]['elapsedMs'] = (monotonic_ns() - began) / 1e6
        assert discussion['turns'][-1]['answer'] == '新的讨论完成。'
        waiting = next(turn for turn in discussion['turns'] if turn['id'] == other['Id'])
        assert waiting['form']['state'] == 'waiting' and choose(waiting, 'pending')[1]['value'] == markers['unconfirmedDraft']
        assert discussion['draft'] == markers['composerDraft'] and discussion['followUps'] == queue
        reopened = success('aiNotebook')
        assert reopened['turns'][-4]['form'] == waiting['form']
        if context_evidence:
            context_evidence.write_text(json.dumps(dict(context=context_observations, targetsRetained=True,
                queue=queue['pauseReason'], confirmedValues=replies[0]['Values']), ensure_ascii=False, indent=2) + '\n')
        print('PASS same-turn retry and ordinary discussion retain prior turns, draft answers and a paused queue')
    finally:
        server.shutdown()
        thread.join()
        server.server_close()


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    repository = Path(__file__).resolve().parents[2]
    bundled = "artifacts/macos/TeXeed.app/Contents/Resources/Runtime/TeXeed.Mac.Bridge"
    parser.add_argument("bridge", nargs="?", type=Path, default=repository / bundled)
    parser.add_argument("--attachment-evidence", type=Path, help="Save the attachment stages for the native layout probe")
    parser.add_argument("--context-evidence", type=Path, help="Save context observations for the failed and retried continuation")
    parser.add_argument("--record-continuation-context", action="store_true", help="Record the compared build's context without asserting parity")
    args = parser.parse_args()
    executable = args.bridge.resolve()
    bridge = [str(executable)]
    if executable.suffix == ".dll":
        bridge.insert(0, os.environ.get("DOTNET", "dotnet"))
    with tempfile.TemporaryDirectory(prefix="texeed-ai-practice-") as directory:
        check_practice(Path(directory), bridge, args.attachment_evidence, args.context_evidence, args.record_continuation_context)
