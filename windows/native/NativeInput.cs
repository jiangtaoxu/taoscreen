using System;
using System.Collections.Generic;
using System.Globalization;
using System.Runtime.InteropServices;
using System.Threading;
using System.Web.Script.Serialization;
using System.Windows.Forms;

namespace TaoScreen {
    public static class NativeInput {
        // INPUT on win-x64: type, padding, then the Win32 input union.
        [StructLayout(LayoutKind.Explicit, Size = 40)]
        private struct Input {
            [FieldOffset(0)] public uint Type;
            [FieldOffset(8)] public ushort VirtualKey;
            [FieldOffset(10)] public ushort ScanCode;
            [FieldOffset(12)] public uint KeyFlags;
            [FieldOffset(16)] public int MouseData;
            [FieldOffset(20)] public uint MouseFlags;
        }

        [DllImport("user32.dll", SetLastError = true)]
        private static extern uint SendInput(uint count, Input[] input, int size);

        [DllImport("user32.dll")]
        private static extern bool SetCursorPos(int x, int y);

        [DllImport("user32.dll")]
        private static extern bool SetProcessDpiAwarenessContext(IntPtr context);

        private static readonly HashSet<int> Keys = new HashSet<int>();
        private static readonly HashSet<int> Buttons = new HashSet<int>();
        private static readonly uint[] MouseDown = { 0x0002, 0x0008, 0x0020 };
        private static readonly uint[] MouseUp = { 0x0004, 0x0010, 0x0040 };
        private static int left, top, width, height;
        private static double wheelX, wheelY;

        public static void Run() {
            if (IntPtr.Size != 8) throw new PlatformNotSupportedException("64-bit Windows is required.");
            SetProcessDpiAwarenessContext(new IntPtr(-4));
            var json = new JavaScriptSerializer { MaxJsonLength = 32768, RecursionLimit = 8 };
            Console.InputEncoding = new System.Text.UTF8Encoding(false);
            try {
                string line;
                while ((line = Console.ReadLine()) != null) {
                    try { Handle(json.Deserialize<Dictionary<string, object>>(line)); }
                    catch (Exception ex) { Console.Error.WriteLine(ex.GetType().Name); }
                }
            } finally { Release(); }
        }

        private static void Handle(Dictionary<string, object> value) {
            switch ((string)value["kind"]) {
                case "bounds":
                    Release();
                    left = Int(value, "x"); top = Int(value, "y");
                    width = Int(value, "width"); height = Int(value, "height");
                    return;
                case "release": Release(); return;
                case "clipboard":
                    var text = (string)value["text"];
                    for (var attempt = 0; attempt < 3; attempt++) {
                        try {
                            if (text.Length == 0) Clipboard.Clear(); else Clipboard.SetText(text, TextDataFormat.UnicodeText);
                            return;
                        } catch (ExternalException) { Thread.Sleep(25); }
                    }
                    return;
            }
            if (width <= 0 || height <= 0) return;
            switch ((string)value["kind"]) {
                case "text": TypeText((string)value["text"]); break;
                case "move": Move(value); break;
                case "button":
                    if (!Move(value)) break;
                    var button = Int(value, "button");
                    var down = (bool)value["down"];
                    if (button >= 0 && button < 3 && Mouse(down ? MouseDown[button] : MouseUp[button], 0)) {
                        if (down) Buttons.Add(button); else Buttons.Remove(button);
                    }
                    break;
                case "key":
                    var key = Int(value, "vk");
                    var pressed = (bool)value["down"];
                    var extended = (bool)value["extended"];
                    if (key <= 0 || key > 255 || !KeyWithModifiers(key, pressed, extended, Int(value, "modifiers"))) break;
                    var identity = key | (extended ? 256 : 0);
                    if (pressed) Keys.Add(identity); else Keys.Remove(identity);
                    break;
                case "scroll":
                    Wheel(ref wheelY, -Number(value, "dy"), 0x0800);
                    Wheel(ref wheelX, Number(value, "dx"), 0x1000);
                    break;
            }
        }

        private static bool Move(Dictionary<string, object> value) {
            var x = Math.Max(0, Math.Min(1, Number(value, "x")));
            var y = Math.Max(0, Math.Min(1, Number(value, "y")));
            return SetCursorPos(left + (int)Math.Round(x * (width - 1)), top + (int)Math.Round(y * (height - 1)));
        }

        private static void Wheel(ref double pending, double pixels, uint flags) {
            pending += pixels;
            var ticks = (int)(pending / 48);
            if (ticks == 0) return;
            pending -= ticks * 48;
            Mouse(flags, ticks * 120);
        }

        private static bool Key(int key, bool down, bool extended) {
            var flags = (down ? 0u : 2u) | (extended ? 1u : 0u);
            return SendInput(1, new[] { new Input { Type = 1, VirtualKey = (ushort)key, KeyFlags = flags } }, 40) == 1;
        }

        private static void TypeText(string text) {
            if (text.Length == 0) return;
            var events = new Input[text.Length * 2];
            for (var index = 0; index < text.Length; index++) {
                events[index * 2] = new Input { Type = 1, ScanCode = text[index], KeyFlags = 4 };
                events[index * 2 + 1] = new Input { Type = 1, ScanCode = text[index], KeyFlags = 6 };
            }
            SendInput((uint)events.Length, events, 40);
        }

        private static bool KeyWithModifiers(int key, bool down, bool extended, int flags) {
            if (key == 91 || key == 92 || (key >= 160 && key <= 165)) return Key(key, down, extended);
            var leftKeys = new[] { 162, 160, 164, 91 };
            var rightKeys = new[] { 163, 161, 165, 92 };
            var temporary = new List<int>();
            for (var i = 0; i < leftKeys.Length; i++) {
                var leftKey = leftKeys[i];
                var rightKey = rightKeys[i];
                if ((flags & (1 << i)) == 0 || Keys.Contains(leftKey) || Keys.Contains(rightKey) || Keys.Contains(rightKey | 256)) continue;
                if (Key(leftKey, true, leftKey == 91)) temporary.Add(leftKey);
            }
            try { return Key(key, down, extended); }
            finally {
                foreach (var modifier in temporary) Key(modifier, false, modifier == 91);
            }
        }

        private static bool Mouse(uint flags, int data) {
            return SendInput(1, new[] { new Input { MouseFlags = flags, MouseData = data } }, 40) == 1;
        }

        private static void Release() {
            foreach (var key in Keys) Key(key & 255, false, (key & 256) != 0);
            foreach (var button in Buttons) Mouse(MouseUp[button], 0);
            Keys.Clear(); Buttons.Clear();
            wheelX = 0; wheelY = 0;
        }

        private static int Int(Dictionary<string, object> value, string key) {
            return Convert.ToInt32(value[key], CultureInfo.InvariantCulture);
        }

        private static double Number(Dictionary<string, object> value, string key) {
            return Convert.ToDouble(value[key], CultureInfo.InvariantCulture);
        }
    }
}
