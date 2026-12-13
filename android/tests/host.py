"""将测试图案和协议回执送到安卓，用于本地模拟器联调。"""

import argparse
import asyncio
import json
import socket
import sys
from pathlib import Path

from aiortc import RTCConfiguration, RTCPeerConnection, RTCSessionDescription, VideoStreamTrack
from aiortc.sdp import candidate_from_sdp
from av import VideoFrame

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "server" / "tests" / "integration"))
import support


class TestPattern(VideoStreamTrack):
    async def recv(self):
        pts, time_base = await self.next_timestamp()
        frame = VideoFrame(640, 360, "yuv420p")
        for i, plane in enumerate(frame.planes):
            values = ((190, 230, 120), (80, 130, 175), (143, 89, 205))[i]
            row = b"".join(bytes([value]) * (plane.width // 3) for value in values[:2])
            row += bytes([values[2]]) * (plane.line_size - len(row))
            plane.update(row * plane.height)
        frame.pts, frame.time_base = pts, time_base
        return frame


def emit(event, **details):
    print(json.dumps({"event": event, **details}, ensure_ascii=False), flush=True)


async def serve(args):
    support.BASE = args.server
    password = sys.stdin.readline().rstrip("\n")
    if not password:
        raise SystemExit("请在标准输入提供本地测试账号密码")
    if args.register:
        status, _, _ = support.request("POST", "/v1/auth/register", {"email": args.email, "password": password})
        if status != 201:
            raise SystemExit(f"无法创建测试账号，HTTP {status}")
    status, result, _ = support.request("POST", "/v1/auth/login", {
        "email": args.email, "password": password, "device_id": support.uid(), "device_name": args.name,
    })
    if status != 200:
        raise SystemExit(f"测试被控端登录失败，HTTP {status}")

    signal = support.EventSocket(result["access_token"])
    sessions = {}
    try:
        if signal.status != 101:
            raise SystemExit(f"无法打开桌面信令，HTTP {signal.status}")

        def send(kind, sid, target, payload=None):
            event = {"type": kind, "id": sid, "to": target}
            if payload is not None:
                event["payload"] = payload
            signal._send(0x1, json.dumps(event).encode("utf-8"))

        while True:
            try:
                event = await asyncio.to_thread(signal.recv, 35)
            except socket.timeout:
                continue
            if event is None:
                raise ConnectionError("桌面信令已关闭")
            kind = event["type"]
            if kind == "hello":
                emit("online", name=args.name)
                continue
            if kind == "heartbeat":
                for sid, (receiver, _) in sessions.items():
                    send("keepalive", sid, receiver)
                continue

            sid, viewer = event.get("id"), event.get("from")
            if kind == "invite":
                emit("invite")
                if args.reject:
                    send("reject", sid, viewer, {"message": "测试被控端拒绝了连接"})
                    continue
                pc = RTCPeerConnection(RTCConfiguration(iceServers=[]))
                sessions[sid] = (viewer, pc)
                pc.addTrack(TestPattern())

                @pc.on("datachannel")
                def on_channel(channel):
                    if channel.label != "control":
                        channel.close()
                        return
                    emit("channel_open")
                    channel.send(json.dumps({"kind": "desktop-session.v1", "locked": args.locked}))

                    @channel.on("message")
                    def on_input(message):
                        if not isinstance(message, str):
                            return
                        value = json.loads(message)
                        details = {key: value[key] for key in ("kind", "key", "button", "down", "x", "y",
                                                              "flags", "clicks", "dx", "dy") if key in value}
                        if value.get("kind") == "clipboard":
                            details["test_text_received"] = value.get("text") == "TaoScreen mobile test"
                        emit("input", **details)

                send("accept", sid, viewer, {"control": not args.view_only, "audio": False, "files": False})
            elif kind == "offer" and sid in sessions:
                _, pc = sessions[sid]
                await pc.setRemoteDescription(RTCSessionDescription(event["payload"]["sdp"], "offer"))
                await pc.setLocalDescription(await pc.createAnswer())
                send("answer", sid, viewer, {"sdp": pc.localDescription.sdp})
                emit("answer")
            elif kind == "candidate" and sid in sessions:
                _, pc = sessions[sid]
                candidate = event["payload"]
                parsed = candidate_from_sdp(candidate["candidate"].removeprefix("candidate:"))
                parsed.sdpMid = candidate.get("mid")
                parsed.sdpMLineIndex = candidate["line"]
                await pc.addIceCandidate(parsed)
            elif kind == "end" and sid in sessions:
                _, pc = sessions.pop(sid)
                await pc.close()
                emit("end")
            elif kind == "error":
                emit("signal_error", code=event.get("payload", {}).get("code"))
    finally:
        signal.close()
        await asyncio.gather(*(pc.close() for _, pc in sessions.values()))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--server", default="http://127.0.0.1:28080")
    parser.add_argument("--email", required=True)
    parser.add_argument("--name", default="WebRTC 测试被控端")
    parser.add_argument("--register", action="store_true")
    parser.add_argument("--view-only", action="store_true")
    parser.add_argument("--locked", action="store_true")
    parser.add_argument("--reject", action="store_true")
    asyncio.run(serve(parser.parse_args()))
