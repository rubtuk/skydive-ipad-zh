#!/usr/bin/env bash
# Modified for the rubtuk iPadOS adaptation (2026); see MODIFICATIONS.md.
set -euo pipefail
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

cat > "$tmp/main.swift" <<'SWIFT'
import Foundation

var chat = CallConversation()
@MainActor func caption(_ issue: ControlIssue? = nil, hidden: Bool = false, paused: Bool = false) -> CallCaption {
    CallCaption(conversation:chat,issue:issue,note:nil,listening:true,paused:paused,hidden:hidden)
}
precondition(caption().lines.isEmpty)
chat.receive(["type":"computer.text","text":"PRIVATE DRAFT"],localSpeech:false)
chat.receive(["type":"response.audio_transcript.done","transcript":"not user speech"],localSpeech:false)
chat.reply(SessionNote(.progress,"loading")!)
precondition(chat.lines.isEmpty)
chat.receive(["type":"input_audio_buffer.speech_started"],localSpeech:false)
precondition(chat.hearing)
let event:[String:Any] = ["type":"conversation.item.input_audio_transcription.completed",
                          "item_id":"1","transcript":"语音文字"]
chat.receive(event,localSpeech:true)
precondition(chat.lines.isEmpty)
chat.receive(event,localSpeech:false)
chat.receive(event,localSpeech:false)
chat.receive(["type":"input_audio_buffer.speech_stopped"],localSpeech:false)
precondition(!chat.hearing && chat.lines.count == 1)
chat.reply(SessionNote(.reply,"第一条回复")!)
let original = caption()
precondition(original.lines.map(\.user) == [true,false])
chat.speech(id:"local",text:"半",final:false)
chat.reply(SessionNote(.reply,"第二条回复")!)
chat.speech(id:"local",text:"完整句子",final:true)
chat.speech(id:"local",text:"过期文字",final:false)
precondition(caption().visibleLines(expanded:false).map(\.text) == ["完整句子","第二条回复"])
precondition(caption().visibleLines(expanded:true).count == 4)
precondition(caption(.screen).visibleLines(expanded:true).isEmpty && caption(.screen).warning)
precondition(caption().visibleLines(expanded:true).count == 4)
let help = SessionNote(.help,"保密")!
let hidden = CallCaption(conversation:chat,issue:nil,note:help,listening:true,paused:false,hidden:true)
precondition(hidden.lines.isEmpty && !hidden.body.contains(help.text))
precondition(caption(paused:true).lines.isEmpty && caption(hidden:true).lines.isEmpty)
for kind in [SessionNote.Kind.help, .reply, .progress, .done] {
    let note = SessionNote(kind,"秘密内容")!
    let frame = CallCaption(conversation:chat,issue:nil,note:note,listening:true,paused:false,hidden:true)
    precondition(frame.title == note.title && frame.body == "已隐藏对话预览")
    precondition(frame.hidden && frame.lines.isEmpty && frame.visibleLines(expanded:true).isEmpty)
}
let paused = caption(.screen,hidden:true,paused:true)
precondition(paused.title == "已暂停" && paused.body == "已隐藏对话预览" && !paused.warning)
let issue = caption(.screen,hidden:true)
precondition(issue.title == ControlIssue.screen.title && issue.body == "已隐藏对话预览" && issue.warning)
for i in 1...22 { chat.speech(id:"id\(i)",text:"问题\(i)",final:true) }
precondition(chat.lines.count == 20 && chat.lines.first?.text == "问题3")
chat = CallConversation()
precondition(caption().lines.isEmpty)
print("Conversation history, partial updates, speaker attribution, privacy and pause passed")
SWIFT
swiftc -swift-version 6 Examples/SharedBrand/SessionNote.swift Examples/CellUseDemo/CallConversation.swift "$tmp/main.swift" -o "$tmp/chat"
"$tmp/chat"

cat > "$tmp/pcm.c" <<'C'
#include "CaptionPCM.h"
#include <assert.h>
int main(void) {
    CaptionPCM p = {0};
    int16_t input[3] = {31, -45, 204};
    int16_t output[CaptionCapacity] = {0};
    captionAppend(&p, input, 3);
    assert(captionRead(&p,output,3) == 0);
    captionEnable(&p,true);
    atomic_store(&p.busy,true);
    captionAppend(&p,input,3);
    assert(p.count == 0);
    atomic_store(&p.busy,false);
    for (int j = 0; j < CaptionCapacity/3 + 10; ++j) captionAppend(&p,input,3);
    assert(captionRead(&p,output,CaptionCapacity) == CaptionCapacity);
    assert(output[0] == 31 && output[CaptionCapacity-1] == 204 && p.samples[0] == 0);
    captionAppend(&p,input,3);
    captionEnable(&p,false);
    assert(p.samples[0] == 0 && captionRead(&p,output,3) == 0);
}
C
clang -IExamples/CellUseDemo -std=c11 -Wall -Wextra -Werror "$tmp/pcm.c" -o "$tmp/pcm"
"$tmp/pcm"
echo "Caption microphone buffer opt-in, contention, bounds and reset passed"
