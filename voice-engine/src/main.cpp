// VOICEVOX と同じ形の HTTP API で話す、日本語音声エンジン。合成は irodori-cpu (Apache-2.0) が行う。
//   voice_engine start       窓を出さずに起動し、使えるようになるまで待つ。もう動いていれば何もしない
//   voice_engine stop        止める
//   voice_engine status      動いていれば 0、いなければ 1 で終わる
//   voice_engine serve       この窓で動かす
//   voice_engine make-voice 見本.wav 出力.voice.gguf
// 設定は、この exe と同じ場所の settings.txt、利用者のフォルダーの engine_settings.txt、指定 (--port 50031 など) の順に
// 読み、あとのものを優先する。利用者のフォルダーは %USERPROFILE%\ExtraVoice で、版を替えても残るもの (設定、自分で足した
// 声、モデル) と記録を置く。環境変数 EXTRA_VOICE_HOME で変えられる。
#define _WIN32_WINNT 0x0A00
#include <winsock2.h>
#include <windows.h>

#include <algorithm>
#include <atomic>
#include <cmath>
#include <chrono>
#include <cctype>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <fstream>
#include <map>
#include <memory>
#include <mutex>
#include <sstream>
#include <stdexcept>
#include <string>
#include <thread>
#include <vector>

#include "cores.h"
#include "error.h"
#include "gguf.h"
#include "json.h"
#include "kernels.h"
#include "options.h"
#include "parallel.h"
#include "resample.h"
#include "speaking.h"
#include "synthesizer.h"
#include "voice-file.h"
#include "wav.h"

using namespace irodori;

namespace {

constexpr const char * kVersion = "0.5.1";
// 声ごとにスタイルを出す。番号は、ノーマルが表の番号、速さ優先が +1000、音質優先が +2000、クリアが +3000。
// ノーマルは起動時の --default で、音質優先 (fine)、速さ優先 (quick)、クリア (clear) のどれかになる。
// クリアは、段階数の多い別のモデル (--clear-model) を渡したときだけ使える。そのぶんメモリも使う。
constexpr const char * kQuickDecoder = "w768-48k";
// 音に戻す部品 (codec) は f32 で計算する。int8 だと、4kHz より上と無音部に雑音が乗る。声の生成は、速さ優先と音質優先では
// int8 (f32 との差は、測定でも耳でもごくわずか)、クリアでは f32 にする。
constexpr Precisions kFast{Precision::Int8, Precision::F32, Precision::F32}, kExact{};
enum Quality { Quick, Fine, Clear };
struct Style {
    const char *name, *flag;
    int offset;
};
constexpr Style kStyles[] = {{"速さ優先", "quick", 1000}, {"音質優先", "fine", 2000}, {"クリア", "clear", 3000}};
constexpr size_t kMaxBody = 1 << 20, kMaxText = 3000;

struct Speaker {
    int id = 0;
    std::string name;
    std::string gender, variant, alias;  // 分からなければ空。alias は前の版での名前
    int age = 0;
    double pace = 1;     // この声だけにかける速さ。間延びする声をほかの声にそろえる
    std::string file[3];  // Quality の順。voice は、使うときか、起動後の手すきの間に読む
    std::string broken[3];
    bool loaded[3] = {false, false, false};
    Voice voice[3];
};

struct Choice {
    Speaker * speaker;
    Quality quality;
};

struct Reply {
    int status = 200;
    std::string type = "application/json", body;
};

struct HttpError : std::runtime_error {
    int status;
    HttpError(int s, const std::string & m) : std::runtime_error(m), status(s) {}
};

/** 一番外側の項目だけを読む。入れ子の配列やオブジェクトは読み飛ばす。 */
class Json {
public:
    explicit Json(const std::string & s) : s_(s) {}

    std::map<std::string, std::string> top() {
        std::map<std::string, std::string> out;
        expect('{');
        if (peek() == '}') return out;
        for (;;) {
            const std::string key = string();
            expect(':');
            out[key] = value();
            const char c = peek();
            at_++;
            if (c == '}') return out;
            if (c != ',') bad();
        }
    }

private:
    [[noreturn]] void bad() const { throw HttpError(422, "JSON を読めません"); }
    char peek() {
        while (at_ < s_.size() && std::isspace((unsigned char) s_[at_])) at_++;
        if (at_ >= s_.size()) bad();
        return s_[at_];
    }
    void expect(char c) {
        if (peek() != c) bad();
        at_++;
    }
    unsigned hex4() {
        if (at_ + 4 > s_.size()) bad();
        unsigned v = 0;
        for (int i = 0; i < 4; i++) {
            const char c = s_[at_++];
            if (!std::isxdigit((unsigned char) c)) bad();
            v = v * 16 + (unsigned) (c <= '9' ? c - '0' : (c | 32) - 'a' + 10);
        }
        return v;
    }
    std::string string() {
        expect('"');
        std::string out;
        while (at_ < s_.size() && s_[at_] != '"') {
            char c = s_[at_++];
            if (c != '\\') {
                out += c;
                continue;
            }
            if (at_ >= s_.size()) bad();
            c = s_[at_++];
            if (c == 'n') out += '\n';
            else if (c == 't') out += '\t';
            else if (c == 'r') out += '\r';
            else if (c == 'b' || c == 'f') out += ' ';
            else if (c != 'u') out += c;
            else {
                unsigned u = hex4();
                if (u >= 0xD800 && u < 0xDC00 && at_ + 6 <= s_.size() && s_[at_] == '\\' && s_[at_ + 1] == 'u') {
                    at_ += 2;
                    u = 0x10000 + ((u - 0xD800) << 10) + ((hex4() - 0xDC00) & 0x3FF);
                }
                if (u < 0x80) out += (char) u;
                else if (u < 0x800) (out += (char) (0xC0 | u >> 6)) += (char) (0x80 | (u & 63));
                else if (u < 0x10000) ((out += (char) (0xE0 | u >> 12)) += (char) (0x80 | (u >> 6 & 63))) += (char) (0x80 | (u & 63));
                else (((out += (char) (0xF0 | u >> 18)) += (char) (0x80 | (u >> 12 & 63))) += (char) (0x80 | (u >> 6 & 63))) += (char) (0x80 | (u & 63));
            }
        }
        if (at_ >= s_.size()) bad();
        at_++;
        return out;
    }
    std::string value() {
        const char c = peek();
        if (c == '"') return string();
        if (c == '{' || c == '[') {
            int depth = 0;
            do {
                const char d = peek();
                if (d == '"') {
                    string();
                    continue;
                }
                if (d == '{' || d == '[') depth++;
                if (d == '}' || d == ']') depth--;
                at_++;
            } while (depth > 0);
            return "";
        }
        std::string out;
        while (at_ < s_.size() && !std::strchr(",}] \t\r\n", s_[at_])) out += s_[at_++];
        return out;
    }

    const std::string & s_;
    size_t at_ = 0;
};

double number(const std::map<std::string, std::string> & m, const char * key, double fallback, double low, double high) {
    const auto it = m.find(key);
    if (it == m.end() || it->second == "null" || it->second.empty()) return fallback;
    char * end = nullptr;
    const double v = std::strtod(it->second.c_str(), &end);
    if (*end || !std::isfinite(v)) throw HttpError(422, std::string(key) + " が数ではありません");
    return std::max(low, std::min(high, v));
}

std::string url_decode(const std::string & s) {
    std::string out;
    for (size_t i = 0; i < s.size(); i++) {
        if (s[i] == '%' && i + 2 < s.size() && std::isxdigit((unsigned char) s[i + 1]) && std::isxdigit((unsigned char) s[i + 2])) {
            out += (char) std::stoi(s.substr(i + 1, 2), nullptr, 16);
            i += 2;
        } else {
            out += s[i] == '+' ? ' ' : s[i];
        }
    }
    return out;
}

class Engine {
public:
    Engine(const std::string & model, const std::string & clear_model, const std::vector<std::string> & tables, const std::string & normal)
        : kernels_(select_kernels(kFast, &why_)), model_(model), synth_(model_, kernels_, kFast), limits_(read_length_limits(model_)) {
        const auto & all = synth_.decoders();
        usable_[Quick] = std::find(all.begin(), all.end(), kQuickDecoder) != all.end();
        if (!clear_model.empty()) {
            clear_model_ = std::make_unique<Gguf>(clear_model);
            clear_ = std::make_unique<Synthesizer>(*clear_model_, kernels_, kExact);
            if (clear_->sample_rate() != synth_.sample_rate()) throw std::runtime_error("2つのモデルの音声の細かさが違います");
            usable_[Clear] = true;
        }
        bool found = false;
        for (int q = 0; q < 3; q++) {
            if (normal != kStyles[q].flag) continue;
            if (!usable_[q]) throw std::runtime_error("--default " + normal + " は、このモデルでは使えません");
            normal_ = (Quality) q;
            found = true;
        }
        if (!found) throw std::runtime_error("--default は fine、quick、clear のどれかです");
        for (const std::string & table : tables) read_voices(table);
        if (speakers_.empty()) throw std::runtime_error("声の表に声がありません");
        std::fprintf(stderr, "計算の方式: %s (%s)、%d スレッド、声 %zu 人、ノーマルは%s\n", kernels_.name, why_, threads(), speakers_.size(), kStyles[normal_].name);
        // 最初のセリフだけ遅くならないよう、起動時に一度話しておく。
        for (int q = 0; q < 3; q++) if (usable_[q]) speak({&speakers_[0], (Quality) q}, "準備ができました。", 1);
    }

    /** 残りの声を読む。声の数が多くても起動を待たせないよう、使えるようになってから別の糸で呼ぶ。ノーマルの分から始める。 */
    void load_rest() {
        for (int i = 0; i < 3; i++) {
            const int q = (normal_ + i) % 3;
            for (Speaker & s : speakers_) {
                if (!usable_[q]) continue;
                while (waiting_ > 0) Sleep(5);  // セリフを先に通す
                std::lock_guard<std::mutex> lock(one_);
                try {
                    load(s, (Quality) q);
                } catch (const std::exception & e) {
                    std::fprintf(stderr, "エラー: %s\n", e.what());
                }
            }
        }
        std::lock_guard<std::mutex> lock(one_);
        synth_.release_speaker_encoder();
        if (clear_) clear_->release_speaker_encoder();
        std::fprintf(stderr, "全員の声を読み終わりました\n");
    }

    Reply answer(const std::string & method, const std::string & path, const std::map<std::string, std::string> & query, const std::string & body) {
        if (method == "GET" && path == "/version") return {200, "application/json", json_string(kVersion)};
        if (method == "GET" && path == "/speakers") return {200, "application/json", speakers()};
        if (path == "/is_initialized_speaker") {
            speaker(query);
            return {200, "application/json", "true"};
        }
        if (method == "POST" && path == "/initialize_speaker") {
            speaker(query);
            return {204, "application/json", ""};
        }
        if (method == "POST" && path == "/audio_query") {
            speaker(query);
            const auto text = query.find("text");
            if (text == query.end()) throw HttpError(422, "text がありません");
            // 文は VOICEVOX の kana の欄に入れて /synthesis まで運ぶ。
            return {200, "application/json",
                    "{\"accent_phrases\":[],\"speedScale\":1.0,\"pitchScale\":0.0,\"intonationScale\":1.0,\"volumeScale\":1.0,"
                    "\"prePhonemeLength\":0.1,\"postPhonemeLength\":0.1,\"pauseLength\":null,\"pauseLengthScale\":1.0,"
                    "\"outputSamplingRate\":48000,\"outputStereo\":false,\"kana\":" + json_string(text->second) + "}"};
        }
        if (method == "POST" && path == "/synthesis") return synthesis(speaker(query), Json(body).top());
        throw HttpError(404, "Not Found");
    }

private:
    /** one_ を持って呼ぶ。 */
    void load(Speaker & s, Quality q) {
        if (!s.broken[q].empty()) throw std::runtime_error(s.broken[q]);
        if (s.loaded[q]) return;
        try {
            // 速さ優先と音質優先は同じモデルなので、同じファイルなら1度だけ読む。
            const int other = q == Quick ? Fine : Quick;
            if (q != Clear && s.loaded[other] && s.file[other] == s.file[q]) s.voice[q] = s.voice[other];
            else s.voice[q] = (q == Clear ? *clear_ : synth_).load_voice(s.file[q]);
            s.loaded[q] = true;
        } catch (const std::exception & e) {
            s.broken[q] = "「" + s.name + "」の声のファイルを読めません: " + e.what();
            throw std::runtime_error(s.broken[q]);
        }
    }

    void read_voices(const std::string & voices) {
        const size_t slash = voices.find_last_of("/\\");
        const std::string folder = slash == std::string::npos ? "" : voices.substr(0, slash + 1);
        std::ifstream f(voices);
        if (!f) throw std::runtime_error("声の表を開けません: " + voices);
        for (std::string line; std::getline(f, line);) {
            if (line.rfind("\xEF\xBB\xBF", 0) == 0) line.erase(0, 3);
            if (!line.empty() && line.back() == '\r') line.pop_back();
            if (line.empty() || line[0] == '#') continue;
            std::istringstream row(line);
            std::string id, name, fine, quick, clear;
            if (!std::getline(row, id, '\t') || !std::getline(row, name, '\t') || !std::getline(row, fine, '\t')) throw std::runtime_error("声の表の行を読めません: " + line);
            // 4列目は速さ優先、5列目はクリアで使う見本。なければ3列目と同じものを使う。
            std::getline(row, quick, '\t');
            std::getline(row, clear, '\t');
            Speaker s;
            // 6列目から、性別 (female、male)、年齢の目安、同じ年代の何人目か、前の版での名前。どれもなくてよい。
            std::string age;
            std::getline(row, s.gender, '\t');
            std::getline(row, age, '\t');
            std::getline(row, s.variant, '\t');
            std::getline(row, s.alias, '\t');
            // 10列目は、この声だけにかける速さ (0.5〜2)。なければ 1。
            std::string pace;
            std::getline(row, pace, '\t');
            if (!pace.empty()) {
                char * end = nullptr;
                s.pace = std::strtod(pace.c_str(), &end);
                if (*end || !(s.pace >= 0.5 && s.pace <= 2)) throw std::runtime_error("話す速さは 0.5 から 2 までの数にしてください: " + line);
            }
            if (!age.empty() && (age.size() > 3 || age.find_first_not_of("0123456789") != std::string::npos)) throw std::runtime_error("年齢を読めません: " + line);
            if (!age.empty()) s.age = std::stoi(age);
            s.id = std::stoi(id);
            s.name = name;
            if (s.id < 0 || s.id >= 1000) throw std::runtime_error("声の番号は 0 から 999 までにしてください: " + line);
            s.file[Fine] = folder + fine;
            s.file[Quick] = folder + (quick.empty() ? fine : quick);
            s.file[Clear] = folder + (clear.empty() ? fine : clear);
            for (int q = 0; q < 3; q++) if (usable_[q] && !std::ifstream(s.file[q])) throw std::runtime_error("声のファイルを開けません: " + s.file[q]);
            // あとの表に同じ番号があれば、そちらを使う。
            const auto same = std::find_if(speakers_.begin(), speakers_.end(), [&](const Speaker & x) { return x.id == s.id; });
            if (same != speakers_.end()) *same = std::move(s);
            else speakers_.push_back(std::move(s));
        }
    }

    Choice speaker(const std::map<std::string, std::string> & query) {
        const auto it = query.find("speaker");
        if (it != query.end()) {
            for (Speaker & s : speakers_) {
                if (std::to_string(s.id) == it->second) return {&s, normal_};
                for (int q = 0; q < 3; q++) if (usable_[q] && std::to_string(s.id + kStyles[q].offset) == it->second) return {&s, (Quality) q};
            }
        }
        throw HttpError(422, "その番号の声はありません");
    }

    /** VOICEVOX の形にはない、声の性別や年齢。知らないソフトは読み飛ばす。 */
    static std::string traits(const Speaker & s) {
        std::string out;
        if (!s.gender.empty()) out += "\"gender\":" + json_string(s.gender) + ",";
        if (s.age > 0) out += "\"age\":" + std::to_string(s.age) + ",";
        if (!s.variant.empty()) out += "\"variant\":" + json_string(s.variant) + ",";
        if (!s.alias.empty()) out += "\"aliases\":[" + json_string(s.alias) + "],";
        return out;
    }

    std::string speakers() const {
        std::string out = "[";
        for (const Speaker & s : speakers_) {
            char uuid[40];
            std::snprintf(uuid, sizeof uuid, "6970706e-766f-4963-8000-%012x", (unsigned) s.id);
            out += std::string(out.size() > 1 ? "," : "") + "{\"name\":" + json_string(s.name) + ",\"speaker_uuid\":\"" + uuid +
                   "\"," + traits(s) + "\"styles\":[{\"name\":\"ノーマル\",\"id\":" + std::to_string(s.id) + ",\"type\":\"talk\"}";
            for (int q = 0; q < 3; q++) {
                if (usable_[q]) out += std::string(",{\"name\":\"") + kStyles[q].name + "\",\"id\":" + std::to_string(s.id + kStyles[q].offset) + ",\"type\":\"talk\"}";
            }
            out += std::string("],\"version\":\"") + kVersion + "\",\"supported_features\":{\"permitted_synthesis_morphing\":\"NOTHING\"}}";
        }
        return out + "]";
    }

    std::vector<float> speak(Choice c, const std::string & text, double speed) {
        Request r;
        r.text = text;
        // モデルは [ ] の中を話し方の指示として読むので、普通の文として渡されたかっこは外す。
        for (char & ch : r.text) if (ch == '[' || ch == ']') ch = ' ';
        r.seed = 7;  // 同じ文は毎回同じ音になる。
        r.decoder = c.quality == Quick ? kQuickDecoder : kOwnDecoder;
        r.length.speed = std::max<double>(limits_.min_speed, std::min<double>(limits_.max_speed, speed * c.speaker->pace));
        std::vector<float> out;
        waiting_++;
        std::lock_guard<std::mutex> lock(one_);
        waiting_--;
        load(*c.speaker, c.quality);
        speak_text(c.quality == Clear ? *clear_ : synth_, r, r.text, c.speaker->voice[c.quality], false, Split::Refused, [&](const float * x, int64_t n) { out.insert(out.end(), x, x + n); });
        return out;
    }

    Reply synthesis(Choice c, const std::map<std::string, std::string> & q) {
        const auto kana = q.find("kana");
        const std::string text = kana == q.end() ? "" : kana->second;
        if (text.size() > kMaxText) throw HttpError(422, "文が長すぎます");
        const double speed = number(q, "speedScale", 1, 0.1, 10), volume = number(q, "volumeScale", 1, 0, 4);
        const double before = number(q, "prePhonemeLength", 0.1, 0, 3), after = number(q, "postPhonemeLength", 0.1, 0, 3);
        const int rate = (int) number(q, "outputSamplingRate", 48000, 8000, 96000);
        const auto stereo = q.find("outputStereo");
        const int channels = stereo != q.end() && stereo->second == "true" ? 2 : 1;
        const auto t0 = std::chrono::steady_clock::now();
        std::vector<float> x;
        if (text.find_first_not_of(" \t\r\n") != std::string::npos) x = speak(c, text, speed);
        if (rate != synth_.sample_rate() && !x.empty()) x = resampler(rate)(std::move(x));
        std::vector<int16_t> pcm((size_t) (before * rate) * channels, 0);
        for (float v : x) pcm.insert(pcm.end(), channels, pcm16((float) (v * volume)));
        pcm.insert(pcm.end(), (size_t) (after * rate) * channels, 0);
        std::string wav = wav_header(rate, (uint32_t) (pcm.size() * 2));
        if (channels == 2) {
            const uint32_t bytes = (uint32_t) rate * 4;
            wav[22] = 2;
            wav[32] = 4;
            std::memcpy(&wav[28], &bytes, 4);
        }
        wav.append(reinterpret_cast<const char *>(pcm.data()), pcm.size() * 2);
        std::fprintf(stderr, "%s(%s): 音声 %.1f秒を %.2f秒で作成\n", c.speaker->name.c_str(), kStyles[c.quality].name, (double) x.size() / rate,
                     std::chrono::duration<double>(std::chrono::steady_clock::now() - t0).count());
        return {200, "audio/wav", std::move(wav)};
    }

    const Resampler & resampler(int rate) {
        std::lock_guard<std::mutex> lock(one_);
        auto & r = resamplers_[rate];
        if (!r) r = std::make_unique<Resampler>(synth_.sample_rate(), rate);
        return *r;
    }

    const char * why_ = "";
    Kernels kernels_;
    Gguf model_;
    Synthesizer synth_;
    LengthLimits limits_;
    std::unique_ptr<Gguf> clear_model_;
    std::unique_ptr<Synthesizer> clear_;
    bool usable_[3] = {false, true, false};
    Quality normal_ = Fine;
    std::vector<Speaker> speakers_;
    std::map<int, std::unique_ptr<Resampler>> resamplers_;
    std::mutex one_;
    std::atomic<int> waiting_{0};
};

void send_all(SOCKET s, const std::string & data) {
    for (size_t at = 0; at < data.size();) {
        const int n = send(s, data.data() + at, (int) std::min<size_t>(data.size() - at, 1 << 20), 0);
        if (n <= 0) return;
        at += (size_t) n;
    }
}

void handle(Engine & engine, SOCKET s) {
    Reply reply;
    try {
        std::string in;
        char buffer[8192];
        size_t head;
        while ((head = in.find("\r\n\r\n")) == std::string::npos) {
            const int n = recv(s, buffer, sizeof buffer, 0);
            if (n <= 0 || in.size() > (64 << 10)) {
                closesocket(s);
                return;
            }
            in.append(buffer, (size_t) n);
        }
        std::istringstream lines(in.substr(0, head));
        std::string method, target, line;
        lines >> method >> target;
        std::getline(lines, line);
        size_t length = 0;
        while (std::getline(lines, line)) {
            const size_t colon = line.find(':');
            if (colon == std::string::npos) continue;
            std::string key = line.substr(0, colon);
            std::transform(key.begin(), key.end(), key.begin(), [](unsigned char c) { return (char) std::tolower(c); });
            if (key == "content-length") length = (size_t) std::strtoull(line.c_str() + colon + 1, nullptr, 10);
            if (key == "transfer-encoding") throw HttpError(411, "Content-Length が必要です");
            // 開いているウェブページから使われないよう、ブラウザーの別サイトからの要求は断る。
            if (key == "origin") throw HttpError(403, "ブラウザーからは使えません");
        }
        if (length > kMaxBody) throw HttpError(413, "本文が大きすぎます");
        std::string body = in.substr(head + 4);
        while (body.size() < length) {
            const int n = recv(s, buffer, sizeof buffer, 0);
            if (n <= 0) {
                closesocket(s);
                return;
            }
            body.append(buffer, (size_t) n);
        }
        std::map<std::string, std::string> query;
        const size_t mark = target.find('?');
        if (mark != std::string::npos) {
            std::istringstream parts(target.substr(mark + 1));
            for (std::string part; std::getline(parts, part, '&');) {
                const size_t eq = part.find('=');
                query[url_decode(part.substr(0, eq))] = eq == std::string::npos ? "" : url_decode(part.substr(eq + 1));
            }
        }
        reply = engine.answer(method, target.substr(0, mark), query, body);
    } catch (const HttpError & e) {
        reply = {e.status, "application/json", "{\"detail\":" + json_string(e.what()) + "}"};
    } catch (const RequestError & e) {
        reply = {422, "application/json", "{\"detail\":" + json_string(e.what()) + "}"};
    } catch (const std::exception & e) {
        std::fprintf(stderr, "エラー: %s\n", e.what());
        reply = {500, "application/json", "{\"detail\":" + json_string(e.what()) + "}"};
    }
    send_all(s, "HTTP/1.1 " + std::to_string(reply.status) + (reply.status < 300 ? " OK" : " Error") + "\r\nContent-Type: " + reply.type +
                    "\r\nContent-Length: " + std::to_string(reply.body.size()) + "\r\nConnection: close\r\n\r\n" + reply.body);
    shutdown(s, SD_SEND);
    closesocket(s);
}

// 起動、停止、重複の確認は、番号ごとに名前を付けた Windows の目印で行う。
constexpr int kAlready = 3;
std::string mark(const char * what, int port) { return std::string("Local\\voice_engine_") + what + "_" + std::to_string(port); }

bool running(int port) {
    const HANDLE h = OpenMutexA(SYNCHRONIZE, FALSE, mark("running", port).c_str());
    if (h) CloseHandle(h);
    return h != nullptr;
}

bool ready(int port) {
    const HANDLE h = OpenEventA(SYNCHRONIZE, FALSE, mark("ready", port).c_str());
    if (!h) return false;
    const bool set = WaitForSingleObject(h, 0) == WAIT_OBJECT_0;
    CloseHandle(h);
    return set;
}

int64_t now_ms() { return std::chrono::duration_cast<std::chrono::milliseconds>(std::chrono::steady_clock::now().time_since_epoch()).count(); }
std::atomic<int> g_active{0};
std::atomic<int64_t> g_last{0};

/** 要求を受けている間と、最後の要求の時刻を記録する。 */
struct Use {
    Use() { g_active++; }
    ~Use() {
        g_last = now_ms();
        g_active--;
    }
};

/** 停止を頼まれるか、idle_minutes のあいだ要求が1つも来なければ終わる。0 なら時間では止まらない。 */
void watch(HANDLE stop, HANDLE is_ready, double idle_minutes) {
    for (;;) {
        const bool asked = WaitForSingleObject(stop, 1000) == WAIT_OBJECT_0;
        const bool idle = idle_minutes > 0 && g_active == 0 && now_ms() - g_last > idle_minutes * 60000;
        if (!asked && !idle) continue;
        ResetEvent(is_ready);
        for (int i = 0; i < 100 && g_active > 0; i++) Sleep(100);
        std::fprintf(stderr, asked ? "停止しました\n" : "使われていないため停止しました\n");
        TerminateProcess(GetCurrentProcess(), 0);
    }
}

std::string quoted(const std::string & a) {
    std::string out = "\"";
    size_t slashes = 0;
    for (char c : a) {
        if (c == '"') out.append(slashes + 1, '\\');
        slashes = c == '\\' ? slashes + 1 : 0;
        out += c;
    }
    return out.append(slashes, '\\') + "\"";
}

/** 窓のない serve を起動し、使えるようになるまで待つ。頼んだ側が終わっても動き続ける。 */
int start(const std::string & exe, const std::string & folder, const std::string & home, const std::vector<std::string> & given, int port) {
    if (ready(port)) {
        std::fprintf(stderr, "もう動いています: http://127.0.0.1:%d\n", port);
        return 0;
    }
    std::string command = quoted(exe) + " serve";
    for (const std::string & a : given) command += " " + quoted(a);
    const std::string log = home + "voice_engine.log";
    command += " --log " + quoted(log);
    HANDLE child = nullptr;
    for (int i = 0; i < 300; i++) {
        if (ready(port)) {
            std::fprintf(stderr, "準備完了: http://127.0.0.1:%d\n", port);
            return 0;
        }
        DWORD code = STILL_ACTIVE;
        if (child) GetExitCodeProcess(child, &code);
        if (child && code != STILL_ACTIVE) {
            CloseHandle(child);
            child = nullptr;
            // kAlready は、同時に起動した別のものに譲ったとき。そちらの準備を待つ。
            if (code != kAlready) throw std::runtime_error("起動できませんでした。詳しくは " + log);
        } else if (!child && !running(port)) {
            STARTUPINFOA si{};
            si.cb = sizeof si;
            PROCESS_INFORMATION pi{};
            // 頼んだ側と一緒に止められないよう、できれば親のまとまりから外す。
            const DWORD flags = CREATE_NO_WINDOW | CREATE_NEW_PROCESS_GROUP;
            std::string line = command;
            BOOL ok = CreateProcessA(exe.c_str(), &line[0], nullptr, nullptr, FALSE, flags | CREATE_BREAKAWAY_FROM_JOB, nullptr, folder.c_str(), &si, &pi);
            if (!ok && GetLastError() == ERROR_ACCESS_DENIED) {
                line = command;
                ok = CreateProcessA(exe.c_str(), &line[0], nullptr, nullptr, FALSE, flags, nullptr, folder.c_str(), &si, &pi);
            }
            if (!ok) throw std::runtime_error("起動できませんでした (Windows の番号 " + std::to_string(GetLastError()) + ")");
            CloseHandle(pi.hThread);
            child = pi.hProcess;
        }
        Sleep(200);
    }
    throw std::runtime_error("60秒待っても準備が終わりません。詳しくは " + log);
}

int stop(int port) {
    const HANDLE h = OpenEventA(EVENT_MODIFY_STATE, FALSE, mark("stop", port).c_str());
    if (!h) {
        std::fprintf(stderr, "動いていません\n");
        return 0;
    }
    SetEvent(h);
    CloseHandle(h);
    for (int i = 0; i < 150 && running(port); i++) Sleep(100);
    if (running(port)) throw std::runtime_error("停止を頼みましたが、まだ終わっていません");
    std::fprintf(stderr, "停止しました\n");
    return 0;
}

int serve(Engine & engine, int port, HANDLE is_ready) {
    WSADATA data;
    if (WSAStartup(MAKEWORD(2, 2), &data) != 0) throw std::runtime_error("通信の準備に失敗しました");
    const SOCKET server = socket(AF_INET, SOCK_STREAM, IPPROTO_TCP);
    const BOOL yes = TRUE;
    setsockopt(server, SOL_SOCKET, SO_EXCLUSIVEADDRUSE, (const char *) &yes, sizeof yes);
    sockaddr_in at{};
    at.sin_family = AF_INET;
    at.sin_port = htons((u_short) port);
    at.sin_addr.s_addr = htonl(INADDR_LOOPBACK);  // このPCの中からだけ使える。
    if (bind(server, (const sockaddr *) &at, sizeof at) != 0 || listen(server, 16) != 0) {
        throw std::runtime_error("番号 " + std::to_string(port) + " は使用中です。--port で変えてください");
    }
    std::fprintf(stderr, "準備完了: http://127.0.0.1:%d\n", port);
    g_last = now_ms();
    SetEvent(is_ready);
    std::thread([&engine] { engine.load_rest(); }).detach();
    for (;;) {
        const SOCKET s = accept(server, nullptr, nullptr);
        if (s == INVALID_SOCKET) continue;
        const DWORD wait = 30000;
        setsockopt(s, SOL_SOCKET, SO_RCVTIMEO, (const char *) &wait, sizeof wait);
        setsockopt(s, SOL_SOCKET, SO_SNDTIMEO, (const char *) &wait, sizeof wait);
        std::thread([&engine, s] {
            const Use use;
            handle(engine, s);
        }).detach();
    }
}

std::string environment(const wchar_t * name) {
    wchar_t value[4096];
    const DWORD n = GetEnvironmentVariableW(name, value, 4096);
    if (n == 0 || n >= 4096) return "";
    std::string out((size_t) WideCharToMultiByte(CP_UTF8, 0, value, (int) n, nullptr, 0, nullptr, nullptr), '\0');
    WideCharToMultiByte(CP_UTF8, 0, value, (int) n, &out[0], (int) out.size(), nullptr, nullptr);
    return out;
}

bool exists(const std::string & path) { return GetFileAttributesA(path.c_str()) != INVALID_FILE_ATTRIBUTES; }

/** 利用者のフォルダー。なければ作る。 */
std::string user_folder() {
    std::string home = environment(L"EXTRA_VOICE_HOME");
    if (home.empty()) {
        home = environment(L"USERPROFILE");
        if (home.empty()) throw std::runtime_error("利用者のフォルダーが分かりません (USERPROFILE がありません)");
        home += "\\ExtraVoice";
    }
    while (home.size() > 3 && (home.back() == '\\' || home.back() == '/')) home.pop_back();
    if (!exists(home) && !CreateDirectoryA(home.c_str(), nullptr) && !exists(home)) throw std::runtime_error("フォルダーを作れません: " + home);
    return home + "\\";
}

/** 「名前=値」の設定を読む。ファイルの場所は folder から数える。 */
void read_settings(const std::string & folder, const std::string & name, std::map<std::string, std::string> & flags) {
    std::ifstream f(folder + name);
    for (std::string line; std::getline(f, line);) {
        if (line.rfind("\xEF\xBB\xBF", 0) == 0) line.erase(0, 3);
        const auto trim = [](std::string t) {
            const size_t a = t.find_first_not_of(" \t\r"), b = t.find_last_not_of(" \t\r");
            return a == std::string::npos ? std::string() : t.substr(a, b - a + 1);
        };
        line = trim(line);
        if (line.empty() || line[0] == '#') continue;
        const size_t eq = line.find('=');
        const std::string key = "--" + trim(line.substr(0, eq));
        if (eq == std::string::npos || !flags.count(key) || key == "--log") throw std::runtime_error(folder + name + " の行を読めません: " + line);
        std::string value = trim(line.substr(eq + 1));
        const bool file = key == "--model" || key == "--voices" || key == "--clear-model";
        if (file && !value.empty() && value.find(':') == std::string::npos && value[0] != '\\') value = folder + value;
        flags[key] = value;
    }
}

double whole_number(std::map<std::string, std::string> & flags, const char * key, int low, int high) {
    const std::string & v = flags[key];
    if (v.empty() || v.size() > 6 || v.find_first_not_of("0123456789") != std::string::npos || std::stoi(v) < low || std::stoi(v) > high) {
        throw std::runtime_error(std::string(key + 2) + " の値が正しくありません: " + v);
    }
    return std::stoi(v);
}

}  // namespace

int main(int argc, char ** argv) {
    SetConsoleOutputCP(CP_UTF8);
    // ファイルへ記録するとき、Windows の実行時ライブラリは標準エラーも溜めることがあるので、すぐ書かせる。
    std::setvbuf(stderr, nullptr, _IONBF, 0);
    try {
        const std::string command = argc > 1 ? argv[1] : "";
        char path[4096];
        const DWORD size = GetModuleFileNameA(nullptr, path, sizeof path);
        if (size == 0 || size >= sizeof path) throw std::runtime_error("この exe の場所が分かりません");
        const std::string exe(path, size), folder = exe.substr(0, exe.find_last_of('\\') + 1);
        std::map<std::string, std::string> flags = {{"--port", "50031"}, {"--threads", "0"}, {"--model", ""}, {"--voices", folder + "voices\\voices.tsv"},
                                                    {"--default", "fine"}, {"--clear-model", ""}, {"--idle-minutes", "0"}, {"--log", ""}};
        const std::string home = user_folder(), mine = "engine_settings.txt";
        if (!exists(home + mine)) CopyFileA((folder + "settings.txt").c_str(), (home + mine).c_str(), TRUE);
        read_settings(folder, "settings.txt", flags);
        read_settings(home, mine, flags);
        std::vector<std::string> files, given;
        for (int i = 2; i < argc; i++) {
            const std::string a = argv[i];
            if (a.rfind("--", 0) != 0) {
                files.push_back(a);
                continue;
            }
            if (!flags.count(a) || i + 1 >= argc) throw std::runtime_error("使えない指定です: " + a);
            flags[a] = argv[++i];
            // 起動するほうは別の場所で動くので、ファイルの場所は省かずに渡す。
            const bool file = a == "--model" || a == "--voices" || a == "--clear-model";
            char whole[4096];
            if (file && !flags[a].empty() && GetFullPathNameA(argv[i], sizeof whole, whole, nullptr) - 1 < sizeof whole - 1) flags[a] = whole;
            given.push_back(a);
            given.push_back(flags[a]);
        }
        if (flags["--model"].empty()) {
            const std::string name = "models\\pdd2.gguf";
            flags["--model"] = (exists(folder + name) && !exists(home + name) ? folder : home) + name;
        }
        const int port = (int) whole_number(flags, "--port", 1, 65535), threads = (int) whole_number(flags, "--threads", 0, 256);
        const double idle = whole_number(flags, "--idle-minutes", 0, 100000);
        if (command == "start") return start(exe, folder, home, given, port);
        if (command == "stop") return stop(port);
        if (command == "status") {
            const bool yes = ready(port);
            std::fprintf(stderr, yes ? "動いています\n" : running(port) ? "準備中です\n" : "動いていません\n");
            return yes ? 0 : 1;
        }
        std::string why;
        // ゲームにCPUを残すため、指定がなければ4つまでにする。
        set_threads(threads > 0 ? threads : std::min(4, default_threads(why)));
        if (command == "make-voice" && files.size() == 2) {
            const Gguf model(flags["--model"]);
            make_voice_file(model, select_kernels(kExact), VoiceRecipe{{files[0]}, model_lufs(model)}, files[1]);
            std::fprintf(stderr, "作成しました: %s\n", files[1].c_str());
            return 0;
        }
        if (command != "serve") {
            std::fprintf(stderr, "voice_engine start | stop | status | serve | make-voice 見本.wav 出力.voice.gguf\n設定は %sengine_settings.txt にあります\n", home.c_str());
            return 2;
        }
        // 重いモデルを読む前に、もう動いていないか確かめる。目印は終わるまで持ち続ける。
        CreateMutexA(nullptr, FALSE, mark("running", port).c_str());
        if (GetLastError() == ERROR_ALREADY_EXISTS) {
            std::fprintf(stderr, "もう動いています: http://127.0.0.1:%d\n", port);
            return kAlready;
        }
        if (!flags["--log"].empty() && std::freopen(flags["--log"].c_str(), "w", stderr)) std::setvbuf(stderr, nullptr, _IONBF, 0);
        const HANDLE is_ready = CreateEventA(nullptr, TRUE, FALSE, mark("ready", port).c_str());
        const HANDLE stop_event = CreateEventA(nullptr, TRUE, FALSE, mark("stop", port).c_str());
        if (!is_ready || !stop_event) throw std::runtime_error("起動の目印を作れません");
        g_last = now_ms();
        g_active = 1;  // 準備中は時間で止めない
        std::thread(watch, stop_event, is_ready, idle).detach();
        SetPriorityClass(GetCurrentProcess(), BELOW_NORMAL_PRIORITY_CLASS);
        // 画面を持たない処理は省電力コアへ回されやすいので、速さを抑えないよう頼む。
        PROCESS_POWER_THROTTLING_STATE power{};
        power.Version = PROCESS_POWER_THROTTLING_CURRENT_VERSION;
        power.ControlMask = PROCESS_POWER_THROTTLING_EXECUTION_SPEED;
        SetProcessInformation(GetCurrentProcess(), ProcessPowerThrottling, &power, sizeof power);
        std::fprintf(stderr, "モデルを読み込んでいます\n");
        if (!exists(flags["--model"])) throw std::runtime_error("モデルがありません。start.bat を一度開くとダウンロードします: " + flags["--model"]);
        std::vector<std::string> tables = {flags["--voices"]};
        if (exists(home + "voices\\voices.tsv")) tables.push_back(home + "voices\\voices.tsv");
        Engine engine(flags["--model"], flags["--clear-model"], tables, flags["--default"]);
        // ほかのソフトがこのエンジンを見つけられるよう、場所を書いておく。
        std::ofstream(home + "engine_path.txt") << exe << "\n";
        g_active = 0;
        return serve(engine, port, is_ready);
    } catch (const std::exception & e) {
        std::fprintf(stderr, "エラー: %s\n", e.what());
        return 1;
    }
}
