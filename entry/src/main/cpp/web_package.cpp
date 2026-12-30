#include "web_package.h"
#include <algorithm>
#include <array>
#include <cstdint>
#include <cstdio>
#include <fstream>
#include <set>
#include <sys/stat.h>
#include <vector>
#include <zlib.h>

namespace harmonygal {
namespace {
using Bytes = std::vector<uint8_t>;
constexpr uint64_t MiB = 1024 * 1024;
constexpr uint64_t MaxInput = 1024 * MiB, MaxTotal = 2048 * MiB;
uint16_t u16(const uint8_t* p) { return p[0] | (p[1] << 8); }
uint32_t u32(const uint8_t* p) { return u16(p) | (uint32_t(u16(p+2)) << 16); }

bool readAt(std::ifstream& f, uint64_t pos, uint8_t* out, size_t len) {
    return bool(f.seekg(pos).read(reinterpret_cast<char*>(out), len));
}
bool validName(const std::string& name) {
    if (name.empty() || name.size() > 768 || name.front() == '/' ||
        std::count(name.begin(), name.end(), '/') > 24) return false;
    for (unsigned char c : name) {
        if (c < 32 || c == 127 || c == '\\' || c == ':') return false;
    }
    for (size_t at = 0; at < name.size();) {
        size_t end = name.find('/', at);
        auto part = name.substr(at, end - at);
        if (part.empty() || part.size()>240 || part=="." || part=="..") return false;
        if (end == std::string::npos) break;
        at = end+1;
    }
    return true;
}
struct Entry {
    std::string name;
    uint32_t packed, size, crc;
    uint64_t offset;
    uint16_t method;
};

// Consume exactly the central directory's compressed length. Never allocate by
// declared expanded size. Stop as soon as actual output exceeds that size.
bool extract(std::ifstream& f, const Entry& e, const std::string& file) {
    std::ofstream out(file, std::ios::binary);
    if (!out || !f.seekg(e.offset)) return false;
    std::array<uint8_t, 32768> input, output;
    z_stream z{};
    if (e.method && inflateInit2(&z, -MAX_WBITS) != Z_OK) return false;
    uint64_t left = e.packed, wrote = 0;
    uint32_t crc = 0;
    bool ok = true, end = false;
    while (ok && !end) {
        if (!z.avail_in && left) {
            const auto n = std::min<uint64_t>(left, input.size());
            if (!f.read(reinterpret_cast<char*>(input.data()), n)) { ok=false; break; }
            z.next_in = input.data(); z.avail_in = n; left -= n;
        }
        uint8_t* data = input.data();
        size_t n = z.avail_in;
        if (e.method) {
            z.next_out = output.data(); z.avail_out = output.size();
            const int rc = inflate(&z, Z_NO_FLUSH);
            if (rc != Z_OK && rc != Z_STREAM_END) { ok=false; break; }
            end = rc == Z_STREAM_END;
            n = output.size() - z.avail_out;
            data = output.data();
        } else {
            end = !left;
            z.avail_in = 0;
        }
        wrote += n;
        if (wrote > e.size || !out.write(reinterpret_cast<char*>(data), n)) { ok=false; break; }
        crc = crc32(crc, data, n);
    }
    if (e.method) inflateEnd(&z);
    out.close();
    return ok && out && !left && !z.avail_in && wrote == e.size && crc == e.crc;
}
} // namespace

std::string ExpandWebPackage(const std::string& archive, const std::string& dest) {
    std::ifstream f(archive, std::ios::binary | std::ios::ate);
    if (!f || f.tellg() < 22 || uint64_t(f.tellg()) > MaxInput) return "!size";
    const auto length = uint64_t(f.tellg());
    Bytes tail(std::min<uint64_t>(65557,length));
    if (!readAt(f,length-tail.size(),tail.data(),tail.size())) return "!read";
    size_t i=tail.size()-22;
    while (u32(&tail[i]) != 0x06054b50 || i+22+u16(&tail[i+20]) != tail.size()) {
        if (i==0) return "!zip";
        --i;
    }
    const auto* footer = &tail[i];
    const uint16_t count=u16(footer+10);
    const uint64_t central=u32(footer+16), limit=length-tail.size()+i;
    if (!count || count>30000 || u32(footer+4) || count!=u16(footer+8) ||
        central+u32(footer+12)!=limit) return "!layout";
    uint64_t next=central,total=0,compressed=0;
    std::vector<Entry> files;
    std::set<std::string> seen;
    std::string home;
    int best=100, candidates=0;
    for (unsigned k=0;k<count;k++) {
        uint8_t h[46], l[30];
        if (next+46>limit || !readAt(f,next,h,46) || u32(h)!=0x02014b50) return "!index";
        const uint16_t len=u16(h+28), flags=u16(h+8), method=u16(h+10);
        const uint32_t type=(u32(h+38)>>16)&0170000;
        if (len==0 || len>768 || u16(h+34) || (flags&~0x080e) || (method!=0 && method!=8) ||
            (type && type!=0100000 && type!=0040000)) return "!format";
        Bytes name(len), local(len);
        if (!readAt(f,next+46,name.data(),len)) return "!name";
        next+=46+len+u16(h+30)+u16(h+32);
        std::string rel(name.begin(),name.end());
        if (!validName(rel) || !seen.insert(rel).second) return "!path";
        const uint64_t pos=u32(h+42);
        if (pos+30>central || !readAt(f,pos,l,30) || u32(l)!=0x04034b50 ||
            u16(l+6)!=flags || u16(l+8)!=method || u16(l+26)!=len ||
            !readAt(f,pos+30,local.data(),len) || name!=local) return "!headers";
        Entry e{rel,u32(h+20),u32(h+24),u32(h+16),pos+30+len+u16(l+28),method};
        if (e.offset+e.packed>central || (!method && e.packed!=e.size) ||
            (total+=e.size)>MaxTotal || (compressed+=e.packed)>length) return "!size";
        if (rel.back()=='/') { if (e.size) return "!dir"; continue; }
        if (rel.substr(0,9)=="__MACOSX/") continue;
        const auto file=rel.substr(rel.rfind('/')+1);
        if (file=="index.html" && e.size) {
            const int depth=std::count(rel.begin(),rel.end(),'/');
            if (depth<best) { home=rel; best=depth; candidates=1; }
            else if (depth==best) ++candidates;
        }
        files.push_back(e);
    }
    if (next!=limit || candidates!=1) return "!entry";
    if (mkdir(dest.c_str(),0700)!=0) return "!mkdir";
    std::set<std::string> dirs;
    for (const auto& e : files) {
        for (size_t slash=e.name.find('/'); slash!=std::string::npos; slash=e.name.find('/',slash+1)) {
            auto path=dest+"/"+e.name.substr(0,slash);
            if (dirs.insert(path).second && mkdir(path.c_str(),0700)!=0) return "!mkdir";
        }
        if (!extract(f,e,dest+"/"+e.name)) return "!crc";
    }
    return home;
}
} // namespace harmonygal
