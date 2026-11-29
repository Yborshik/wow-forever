# lua.ps1 - Read-LuaSavedVar: SavedVariables parser. Dot-sourced by common.ps1. ASCII only.

# ---------- Lua SavedVariables parser (compiled C#; ~100x faster than a char-by-char PowerShell loop) ----------
# Tables become case-insensitive OrderedDictionary (like [ordered]@{}) with string keys; array parts get
# keys "1","2",...; numbers are [double], plus strings, booleans and $null.
if (-not ('WfLua' -as [type])) {
    Add-Type -TypeDefinition @'
using System; using System.Text; using System.Globalization; using System.Collections.Specialized;
public static class WfLua {
    public static object ParseVar(string s, string name) {
        var m = System.Text.RegularExpressions.Regex.Match(s, "(?m)^\\s*" + System.Text.RegularExpressions.Regex.Escape(name) + "\\s*=\\s*");
        if (!m.Success) return null;
        int i = m.Index + m.Length; return Val(s, ref i);
    }
    static void Ws(string s, ref int i) {
        while (i < s.Length) {
            char c = s[i];
            if (char.IsWhiteSpace(c) || c == ',' || c == ';') i++;
            else if (c == '-' && i + 1 < s.Length && s[i + 1] == '-') { while (i < s.Length && s[i] != '\n') i++; }
            else break;
        }
    }
    static string Str(string s, ref int i) {
        char q = s[i++]; var sb = new StringBuilder();
        while (i < s.Length) {
            char c = s[i];
            if (c == q) { i++; break; }
            if (c != '\\') { sb.Append(c); i++; continue; }
            char n = s[i + 1]; i += 2;
            switch (n) {
                case 'n': sb.Append('\n'); break;
                case 't': sb.Append('\t'); break;
                case 'r': sb.Append('\r'); break;
                case '\n': sb.Append('\n'); break;
                default:
                    if (char.IsDigit(n)) {   // \ddd decimal byte
                        int v = n - '0', k = 1;
                        while (k < 3 && i < s.Length && char.IsDigit(s[i])) { v = v * 10 + (s[i] - '0'); i++; k++; }
                        sb.Append((char)v);
                    } else sb.Append(n);
                    break;
            }
        }
        return sb.ToString();
    }
    static object Val(string s, ref int i) {
        Ws(s, ref i);
        if (i >= s.Length) throw new FormatException("unexpected end of file");
        char c = s[i];
        if (c == '{') return Table(s, ref i);
        if (c == '"' || c == '\'') return Str(s, ref i);
        int st = i;
        while (i < s.Length && (char.IsLetterOrDigit(s[i]) || s[i] == '.' || s[i] == '-' || s[i] == '+')) i++;
        string w = s.Substring(st, i - st);
        if (w == "true") return true; if (w == "false") return false; if (w == "nil") return null;
        double d;
        if (w.Length > 0 && double.TryParse(w, NumberStyles.Float, CultureInfo.InvariantCulture, out d)) return d;
        throw new FormatException("bad Lua value '" + w + "' at offset " + st);
    }
    static OrderedDictionary Table(string s, ref int i) {
        i++; var t = new OrderedDictionary(StringComparer.OrdinalIgnoreCase); int arr = 1;
        while (true) {
            Ws(s, ref i);
            if (i >= s.Length) throw new FormatException("unclosed table");
            char c = s[i];
            if (c == '}') { i++; return t; }
            if (c == '[') {
                i++; Ws(s, ref i);
                object k = Val(s, ref i);
                string key = k is double ? ((long)Math.Round((double)k)).ToString(CultureInfo.InvariantCulture) : Convert.ToString(k, CultureInfo.InvariantCulture);
                Ws(s, ref i); i++;   // ']'
                Ws(s, ref i); i++;   // '='
                t[key] = Val(s, ref i);
            } else {
                t[arr.ToString(CultureInfo.InvariantCulture)] = Val(s, ref i); arr++;
            }
        }
    }
}
'@
}
# Parses one global (e.g. CraftAdvisorDB) out of a SavedVariables file; $null if it isn't there.
function Read-LuaSavedVar([string]$Path, [string]$Name) { [WfLua]::ParseVar([IO.File]::ReadAllText($Path), $Name) }
