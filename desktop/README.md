# PetSense desktop

A floating 3D macOS companion with five cats and five dogs. Drag the pet to
move it, Option-drag to rotate it, click to open chat, or right-click for
controls. **找回桌宠 / Recenter Pet** puts it back in the corner.

桌宠有五只猫和五只狗。拖动可移动，按住 Option 拖动可转身；点击打开聊天，
右键切换品种或动作。摄像头按需开启，不请求录屏权限。

## 语言 / Language

在聊天窗口或右键菜单选择 **语言 → 中文 / English**。界面、动作菜单、训练、
语音试听和麦克风听写一起切换。上次的选择会自动保存。已有聊天不会被翻译，
已学的口令会原样保留。

Choose **语言 / Language** in chat or the pet's context menu. The interface,
action menus, training, voice previews and dictation switch together. The app
remembers your choice. Existing messages and learned phrases are unchanged.

## 它记得什么 / What it remembers

打开聊天，点 **它记得什么**。选一个场景（累、难过、有压力），再选
你希望它安静陪伴、先听你说，还是帮你想一小步。点击 **记住这条** 后，
这个偏好会留在本机，重开应用、开新对话或换一只猫狗都不会丢掉。
例如：记住「我累的时候 → 安静陪我」，再说「今天好累」。
已保存的偏好可以修改或忘记，不会自动保存聊天、录音或模型猜测的情绪。

Open **Memory** and teach a preference for being tired, sad or
stressed. Select **Remember this** to keep it on this Mac across launches
and pet changes. For example, teach **When I'm tired → Quiet company** and
say **I'm tired**. The pet can answer simple self-reports without a chat
model. Broader conversations use the saved preferences only as optional
guidance for the local model. Edit or forget any preference at any time.

Use **Add a custom memory** to write your own note. Optional comma-separated
keywords restrict when a note is included in the local chat. Or enter
**记住：平时叫我小俊** / **Remember: please call me Jun** and confirm the
proposed note. Custom notes can be edited or forgotten separately from the
existing preset preferences.

## Try training without a model

Right-click the pet and select **听它说话 / Say Hello** to hear a built-in greeting.
Under **宠物声音 / Pet Voice** you can pick one of five voice presets. Open the chat
window's voice picker to audition each without changing the selection.
The chosen preset is saved per breed. These are local voice styles built
from installed macOS voices and adjustments to pitch and speed, not
five downloaded voices; two styles may use the same underlying voice.
Type or say **坐下 / Sit** to see it sit and hear a short acknowledgement.
Say **站起来 / Stand up** to return to idle. These are local commands, not generated chat.
**走一走**, **小跑** and **跑步** move the pet a short distance within the current
screen while playing the matching animation. **转身 → 面向我** restores a
front view. The supplied models have no lie-down clip.

Open **Chat / Train**, expand **Train your pet**, and teach **park it** →
**Sit**. Send the same phrase in the chat box. The pet will sit and
speak its acknowledgement. Custom phrases can be written in either language.
Training is saved on this Mac per breed. This is command learning and
conversation preferences, not changes to the language model's weights.

In local chat, try “When I vent, just listen first” or “我想吐槽的时候，先听我说”.
Choose **Remember** to save the preference, or **Don't save** to dismiss it.
After reopening PetSense, say “I want to vent” or “我想吐槽一下” to use it.
You can update or forget it under **What it remembers → Preset support
preferences**. Only the confirmed preference is saved, not a recording or
the original exchange.

Turn on **What it remembers → Learn from each chat** to teach without a
confirmation on each reply. Try “Call me Jun”, “I prefer short replies”, or
“I like jazz”, then start a new chat and ask “What should you call me?” or
“What music do I like?” You can review or forget learned preferences from the
same menu. The app checks each user turn for supported explicit preferences;
it doesn't save ordinary turns or retrain the language model. A new statement
about the same preference replaces the earlier one.

With learning on, cloud calls request Gemini's input transcription and keep
only supported preferences, not full transcripts. Learned reply length and
listen-first style are sent to Gemini only when **Share reply style with Gemini
for this call** is selected. Other memories are not sent.

## Enable real chat with a local model

The bundled Apple silicon build includes its local chat model. For a build
without bundled models, install [Ollama for macOS](https://ollama.com/download/mac), then start it
and use **Connect chat → Download chat model** in PetSense. The optional
terminal equivalent downloads the [Qwen2.5 1.5B model](https://ollama.com/library/qwen2.5:1.5b):

```sh
ollama pull qwen2.5:1.5b
```

The bundled model runs on this Mac. The Ollama alternative connects only to
`127.0.0.1:11434`. PetSense passes recent turns back to
the local model so it can answer follow-up questions in the language you use.
The transcript is in memory until a new chat, a pet change, or app quit.
Click **开始对话 / Start voice chat** once, speak and pause. While PetSense
speaks, dictation is stopped; it automatically listens again after the
reply. Closing chat or selecting **结束对话 / End voice chat** stops the
session. No recording file is required. This is hands-free turn-taking,
not simultaneous speech or a video call. Dictation requires an available
Apple on-device recognizer in the selected language. Replies use the
installed macOS voices.

## Adapt local voice replies

Before starting local voice chat, open **Voice and camera → Adapt replies
to voice and face cues**. The audio check reads pitch variation and level
from the microphone, separately from the transcript. With the optional camera
and OpenCV face model on, estimates across multiple face crops provide an
independent expression cue. The companion combines the available signals
before replying. A brief reassurance like “I'm okay” can get a gentle offer
of company when the cues support it; normal conversation follows.

The response plan separates wording from speech delivery, following the
[EmpaAva design](https://github.com/1114531938/EmpaAva_System/blob/main/docs/AGENT_ARCHITECTURE.md)
and [PHILIA's prosody stage](https://github.com/team-university-projects/PHILIA-emotionally-aware-conversational-companion).
Happy cues can lean celebratory; sad cues can offer company; angry cues
prioritize listening; fearful cues can slow the reply; disgust and surprise
are invitations to clarify, not grounds to presume what happened. A neutral
or conflicting cue leaves delivery natural. The chosen voice stays the same.
PetSense follows directly expressed feelings or requests before visual cues.
The existing Gemini Live call is unchanged.

## Gemini expression-linked voice

Choose **Cloud call → Expression-linked**, enter a Gemini API key, then
optionally enable **Use facial cues in this call** and start. Speak naturally,
pause, and let the pet finish before speaking again. This mode uses the
text-generation endpoint, not Gemini Live audio: local speech recognition
and sensing run before the request, then local voices play Gemini's reply.
Only the current transcript, up to four recent question-and-reply pairs
from this linked call, and a short reply instruction go to Gemini.
No camera frames, recordings, face scores, or saved memories are sent.
The key stays in memory and is dropped when the call ends. No more than
12 requests can be sent in a five-minute session; Gemini can charge for usage.

**Let my pet check in when I'm quiet** is a separate opt-in. During an
active local voice chat, it can make one unprompted check-in if the face
model consistently reports a strong sad-looking expression across frames.
Neither feature diagnoses emotions. No camera or ambiguous cues means no
face-based check-in; ordinary conversation still works. The original
MELD model is still an optional English-only input. Audio and video are
processed on this Mac. Building with face sensing takes the MobileFaceNet
model and license, the YuNet model and license, and an arm64 OpenCV Python
runtime directory as arguments 7 through 11 to `build.sh`.

## Optional interruptible cloud voice

In English, **Cloud call → Use local camera** runs the same local PetSense
model while Gemini handles the call. Camera frames and tentative affect
results stay on this Mac. The call does not await the observer; the floating
label shows which inputs reached the model and may show no clear estimate. Turning
the switch off or hanging up stops the local camera and clears the result.
The cloud-call camera follows [PHILIA's face-first processing design](https://github.com/team-university-projects/PHILIA-emotionally-aware-conversational-companion#architecture):
macOS Vision finds a single face with visible eyes and lips, then only that
region enters the existing fusion model. Frames without a usable single face
are skipped. This is a new preprocessing path, not a claim that the model's
emotion accuracy has improved on live camera inputs.
The side-branch design adapts [LiveKit's background observer example](https://livekit.com/blog/observer-pattern-voice-agent-guardrails)
to the native app; it does not require a LiveKit server or transmit video.

When the cloud call connects, the setup sheet closes and the pet shows a
floating control strip. The speech bubble shows or hides live captions for
both speakers, learning notices, and the affect label without stopping the call.
Captions stay in memory for the call and are cleared on hang-up. The
camera button controls local sensing, and the red phone ends the call. The
strip uses the native mini-player interaction seen in [Spot](https://github.com/joelmoss/spot)
and stays attached to PetSense; there is no separate call window to manage.

**Realtime voice** opens in the Mac app. Enter a Gemini API key and choose
**Start call**. Speak normally, including while your pet is replying, and
choose **Hang up** to disconnect. No browser or local relay is needed. Calls
have a five-minute limit; audio streamed during a call goes to Gemini and
may incur charges. Camera frames and local affect cues are not sent to Gemini
and do not change its spoken replies. The key is not saved.

## Optional English emotion preview

**Voice and camera → Preview camera** checks your webcam independently of
the model and microphone. The preview is local, closes when you leave
the panel, and automatically stops after 12 seconds.

The private build, made with the fourth argument pointing to your own
camera runtime files, includes **Set Up Emotion.command**. After opting
in to the one-time dependency and encoder download, reopen PetSense and
select English. **Voice and camera → Enable affect sensing** can use raw
microphone audio and its transcript; **Use camera during chat** adds sampled
frames only for a listening turn. Camera is off by default. If there are no
frames, chat continues with the available inputs. Turn the camera off at any
time to drop its pending frames; the status lists what was actually analysed
for the last turn. No audio/video is saved or passed to Ollama. The original weights supply a tentative tone hint;
ordinary chat works even when the optional model isn't ready. This does
not validate the classifier on Chinese or on a user's webcam.

The silence-endpoint logic was adapted from
[Open-LLM-VTuber's VAD state machine](https://github.com/Open-LLM-VTuber/Open-LLM-VTuber/blob/main/src/open_llm_vtuber/vad/silero.py)
(see the [MIT notice](third_party/Open-LLM-VTuber-LICENSE.txt)). This port
uses microphone level and macOS's on-device dictation; it does not bundle
Silero, the upstream character, or its desktop client. The chat backend is
the existing [Ollama](https://github.com/ollama/ollama) local runtime.

## Build

With Xcode Command Line Tools, build with the two asset folders:

```sh
bash desktop/build.sh ./build /path/to/Vinish_Cats /path/to/Vinish_Dogs
```

The app is signed for local development, not notarized for public distribution.
All ten bundled models are by [vinish.dev](https://vinish.dev/free-3d-models/):
[cats](https://vinish.dev/free-3d-models/cats) and
[dogs](https://vinish.dev/free-3d-models/dogs), under
[CC BY 4.0](https://creativecommons.org/licenses/by/4.0/).
The GLBs are bundled unchanged. Credits are in both asset folders and in the
app's **模型署名** menu.
