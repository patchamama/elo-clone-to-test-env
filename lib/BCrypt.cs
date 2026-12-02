// bcrypt ($2a$/$2b$/$2y$) for the ELO Access Manager, which stores user passwords as plain bcrypt hashes.
// The Blowfish initial state is the fractional part of pi in hexadecimal: it is computed here with a Machin
// formula instead of being typed as 1042 constants, and checked against the published first and last words.
using System;
using System.Numerics;
using System.Security.Cryptography;
using System.Text;

public static class EloBCrypt
{
    const string Alphabet = "./ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789";
    static uint[] piWords;

    static BigInteger ArcTanInverse(int x, BigInteger unity)
    {
        BigInteger x2 = (BigInteger)x * x, term = unity / x, sum = term;
        for (int n = 3, sign = -1; !term.IsZero; n += 2, sign = -sign)
        {
            term /= x2;
            sum += sign * (term / n);
        }
        return sum;
    }

    // 18 P-array words followed by the four 256-word S-boxes.
    public static uint[] PiWords()
    {
        if (piWords != null) return piWords;
        const int count = 18 + 1024, guard = 64;
        int bits = count * 32;
        BigInteger unity = BigInteger.One << (bits + guard);
        BigInteger pi = 16 * ArcTanInverse(5, unity) - 4 * ArcTanInverse(239, unity);
        BigInteger fraction = (pi - 3 * unity) >> guard;
        var words = new uint[count];
        for (int i = count - 1; i >= 0; i--) { words[i] = (uint)(fraction & uint.MaxValue); fraction >>= 32; }
        if (words[0] != 0x243F6A88u || words[17] != 0x8979FB1Bu || words[18] != 0xD1310BA6u || words[count - 1] != 0x3AC372E6u)
            throw new InvalidOperationException("Blowfish constants could not be derived from pi");
        piWords = words;
        return words;
    }

    sealed class State
    {
        public uint[] P = new uint[18];
        public uint[] S = new uint[1024];
        public State()
        {
            uint[] w = PiWords();
            Array.Copy(w, 0, P, 0, 18);
            Array.Copy(w, 18, S, 0, 1024);
        }
        uint F(uint x) { return ((S[x >> 24] + S[256 + ((x >> 16) & 0xFF)]) ^ S[512 + ((x >> 8) & 0xFF)]) + S[768 + (x & 0xFF)]; }
        public void Encipher(ref uint l, ref uint r)
        {
            l ^= P[0];
            for (int i = 0; i <= 14; i += 2) { r ^= F(l) ^ P[i + 1]; l ^= F(r) ^ P[i + 2]; }
            uint t = r ^ P[17]; r = l; l = t;
        }
        static uint Word(byte[] data, ref int offset)
        {
            uint w = 0;
            for (int i = 0; i < 4; i++) { w = (w << 8) | data[offset]; offset = (offset + 1) % data.Length; }
            return w;
        }
        public void Expand(byte[] salt, byte[] key)
        {
            int k = 0, s = 0;
            for (int i = 0; i < 18; i++) P[i] ^= Word(key, ref k);
            uint l = 0, r = 0;
            for (int i = 0; i < 18; i += 2)
            {
                if (salt != null) { l ^= Word(salt, ref s); r ^= Word(salt, ref s); }
                Encipher(ref l, ref r); P[i] = l; P[i + 1] = r;
            }
            for (int i = 0; i < 1024; i += 2)
            {
                if (salt != null) { l ^= Word(salt, ref s); r ^= Word(salt, ref s); }
                Encipher(ref l, ref r); S[i] = l; S[i + 1] = r;
            }
        }
    }

    static string Encode(byte[] d, int length)
    {
        var sb = new StringBuilder();
        int off = 0;
        while (off < length)
        {
            int c1 = d[off++];
            sb.Append(Alphabet[(c1 >> 2) & 0x3f]);
            c1 = (c1 & 0x03) << 4;
            if (off >= length) { sb.Append(Alphabet[c1 & 0x3f]); break; }
            int c2 = d[off++];
            c1 |= (c2 >> 4) & 0x0f;
            sb.Append(Alphabet[c1 & 0x3f]);
            c1 = (c2 & 0x0f) << 2;
            if (off >= length) { sb.Append(Alphabet[c1 & 0x3f]); break; }
            c2 = d[off++];
            c1 |= (c2 >> 6) & 0x03;
            sb.Append(Alphabet[c1 & 0x3f]);
            sb.Append(Alphabet[c2 & 0x3f]);
        }
        return sb.ToString();
    }

    static int Index(char c)
    {
        int i = Alphabet.IndexOf(c);
        if (i < 0) throw new FormatException("Invalid bcrypt salt character");
        return i;
    }

    static byte[] Decode(string s, int maxBytes)
    {
        var bytes = new System.Collections.Generic.List<byte>();
        int off = 0;
        while (off < s.Length - 1 && bytes.Count < maxBytes)
        {
            int c1 = Index(s[off++]), c2 = Index(s[off++]);
            bytes.Add((byte)((c1 << 2) | ((c2 & 0x30) >> 4)));
            if (bytes.Count >= maxBytes || off >= s.Length) break;
            int c3 = Index(s[off++]);
            bytes.Add((byte)(((c2 & 0x0f) << 4) | ((c3 & 0x3c) >> 2)));
            if (bytes.Count >= maxBytes || off >= s.Length) break;
            int c4 = Index(s[off++]);
            bytes.Add((byte)(((c3 & 0x03) << 6) | c4));
        }
        return bytes.ToArray();
    }

    public static string Hash(string password, string settings)
    {
        // settings: "$2a$10$" + 22 salt characters (a full hash is accepted too).
        if (settings == null || settings.Length < 29 || settings[0] != '$' || settings[1] != '2' || settings[3] != '$' || settings[6] != '$')
            throw new FormatException("Invalid bcrypt settings");
        char minor = settings[2];
        if (minor != 'a' && minor != 'b' && minor != 'y') throw new FormatException("Unsupported bcrypt variant");
        int cost = int.Parse(settings.Substring(4, 2));
        if (cost < 4 || cost > 31) throw new FormatException("Invalid bcrypt cost");
        string saltText = settings.Substring(7, 22);
        byte[] salt = Decode(saltText, 16);

        byte[] raw = Encoding.UTF8.GetBytes(password ?? "");
        int keyLength = Math.Min(raw.Length + 1, 72);
        byte[] key = new byte[keyLength];
        Array.Copy(raw, key, Math.Min(raw.Length, keyLength));

        var st = new State();
        st.Expand(salt, key);
        long rounds = 1L << cost;
        for (long i = 0; i < rounds; i++) { st.Expand(null, key); st.Expand(null, salt); }

        uint[] text = { 0x4f727068, 0x65616e42, 0x65686f6c, 0x64657253, 0x63727944, 0x6f756274 }; // "OrpheanBeholderScryDoubt"
        for (int i = 0; i < 64; i++)
            for (int j = 0; j < 6; j += 2) st.Encipher(ref text[j], ref text[j + 1]);
        byte[] output = new byte[24];
        for (int i = 0; i < 6; i++)
        {
            output[4 * i] = (byte)(text[i] >> 24); output[4 * i + 1] = (byte)(text[i] >> 16);
            output[4 * i + 2] = (byte)(text[i] >> 8); output[4 * i + 3] = (byte)text[i];
        }
        return "$2" + minor + "$" + cost.ToString("00") + "$" + saltText + Encode(output, 23);
    }

    public static string NewHash(string password, int cost)
    {
        byte[] salt = new byte[16];
        using (var rng = RandomNumberGenerator.Create()) rng.GetBytes(salt);
        return Hash(password, "$2a$" + cost.ToString("00") + "$" + Encode(salt, 16));
    }

    public static bool Verify(string password, string hash)
    {
        if (string.IsNullOrEmpty(hash) || hash.Length != 60) return false;
        string computed;
        try { computed = Hash(password, hash); } catch (FormatException) { return false; }
        int diff = 0;
        for (int i = 0; i < 60; i++) diff |= computed[i] ^ hash[i];
        return diff == 0;
    }
}
