#include "include/ASDCPBridge.h"

#import <Foundation/Foundation.h>

#include <AS_DCP.h>
#include <MXF.h>
#include <AS_02.h>
#include <AS_02_IAB.h>
#include <Metadata.h>
#include <KM_util.h>
#include <KM_fileio.h>
#include <KM_prng.h>

#include <string>
#include <cstring>
#include <cstdio>
#include <vector>
#include <list>
#include <exception>
#include <new>

using namespace ASDCP;

// MARK: - ST 377-4 MCA labelling
//
// RDD 52 §10.3.1 makes the sound MXF signal ChannelAssignment =
// Configuration 4 (Wild Track Format), and Configuration 4 means "the layout
// is described by MCA labels". Claiming it without the labels — which is what
// we shipped — makes easyDCP fail every composition with "MCA Framework
// Labeling is required". The two belong together.
//
// asdcplib's PCM writer takes no MCA argument, but `PCM::MXFWriter` exposes
// `OP1aHeader()` with a "direct manipulation … caveat emptor" warning, and
// that is the intended door: objects added between OpenWrite and Finalize
// land in the header that Finalize rewrites. Verified on a real 5.1 MXF —
// the resulting file carries sg51/chL/chC/chLFE where the previous one
// carried nothing.
//
// `ASDCP_MCAConfigParser` builds the AudioChannelLabelSubDescriptors, the
// SoundfieldGroupLabelSubDescriptor and the MCALinkID that ties them
// together, so the caller supplies a string like "51(L,R,C,LFE,Ls,Rs),HI"
// and nothing here needs to know the label ULs.
// RDD 52 §10.3.1 Table 3 layouts, keyed by channel count. Used when the
// caller asks for "auto" — a Bv2.1 package MUST carry MCA labelling, and the
// app cannot always know the channel count: nothing in the read path reports
// it, but `FillAudioDescriptor` gives it here for free.
//
// Returning nullptr for an unknown count is deliberate. Guessing a layout for,
// say, 4 channels would label the file with a bed that is not what it holds,
// which is worse than the missing labels it replaces.
static const char *default_mca_for_channels(unsigned int channels)
{
    switch (channels) {
    case 1: return "M(C)";
    case 2: return "L,R";              // this build has no "20" group symbol
    case 6: return "51(L,R,C,LFE,Ls,Rs)";
    case 8: return "71(L,R,C,LFE,Lss,Rss,Lrs,Rrs)";
    default: return nullptr;
    }
}

// Reg-XML (ST 2001-1) for one sub-descriptor, in the AAF registry namespace
// RDD 52 §8.6.4 names. Emitted from the objects actually attached to the MXF,
// never from a second parse: the MCALinkID that ties a channel to its
// soundfield group is generated per parse, so a re-parse would produce a CPL
// that describes a DIFFERENT layout from the one in the file — and §8.6.4
// requires the CPL to mirror the track file exactly.
static void append_xml_escaped(std::string &out, const std::string &in)
{
    for (char c : in) {
        switch (c) {
            case '&': out += "&amp;"; break;
            case '<': out += "&lt;"; break;
            case '>': out += "&gt;"; break;
            default: out += c;
        }
    }
}

// One optional UTF16 property, emitted only when the descriptor carries it.
// §8.6.4 asks for a MIRROR: a property the file does not set must not appear,
// and a property it does set must not be left out.
static void append_mca_text(std::string &xml, const char *name,
                            const MXF::optional_property<MXF::UTF16String> &value)
{
    if (value.empty()) return;
    xml += "                    <r1:"; xml += name; xml += ">";
    append_xml_escaped(xml, value.const_get());
    xml += "</r1:"; xml += name; xml += ">\n";
}

static void append_mca_element(std::string &xml, MXF::MCALabelSubDescriptor *d,
                               const char *elementName)
{
    char buf[128];
    xml += "                  <r0:"; xml += elementName; xml += ">\n";

    d->InstanceUID.EncodeHex(buf, sizeof(buf));
    xml += "                    <r1:InstanceID>urn:uuid:"; xml += buf; xml += "</r1:InstanceID>\n";

    d->MCALabelDictionaryID.EncodeString(buf, sizeof(buf));
    // Reg-XML carries a UL as a urn, not as bare dotted hex.
    xml += "                    <r1:MCALabelDictionaryID>urn:smpte:ul:"; xml += buf;
    xml += "</r1:MCALabelDictionaryID>\n";

    d->MCALinkID.EncodeHex(buf, sizeof(buf));
    xml += "                    <r1:MCALinkID>urn:uuid:"; xml += buf; xml += "</r1:MCALinkID>\n";

    xml += "                    <r1:MCATagSymbol>";
    append_xml_escaped(xml, d->MCATagSymbol);
    xml += "</r1:MCATagSymbol>\n";

    if (!d->MCATagName.empty()) {
        xml += "                    <r1:MCATagName>";
        append_xml_escaped(xml, d->MCATagName.const_get());
        xml += "</r1:MCATagName>\n";
    }
    if (!d->MCAChannelID.empty()) {
        snprintf(buf, sizeof(buf), "%u", d->MCAChannelID.const_get());
        xml += "                    <r1:MCAChannelID>"; xml += buf; xml += "</r1:MCAChannelID>\n";
    }
    if (!d->RFC5646SpokenLanguage.empty()) {
        xml += "                    <r1:RFC5646SpokenLanguage>";
        append_xml_escaped(xml, d->RFC5646SpokenLanguage.const_get());
        xml += "</r1:RFC5646SpokenLanguage>\n";
    }
    // The descriptive properties of ST 377-4. Emitting a SUBSET is what broke:
    // easyDCP compares the CPL node against the track file property by
    // property, so a SoundfieldGroupLabelSubDescriptor carrying MCATitle in
    // the MXF and not in the CPL is reported as
    // "Value '' of element '' not expected value 'Audio Title'" — the empty
    // value being the CPL's silence, the expected one being the file's truth.
    // Order follows the 335 registry (and asdcplib's declaration order), which
    // is the order an easyDCP-authored package that passes validation uses.
    append_mca_text(xml, "MCATitle", d->MCATitle);
    append_mca_text(xml, "MCATitleVersion", d->MCATitleVersion);
    append_mca_text(xml, "MCATitleSubVersion", d->MCATitleSubVersion);
    append_mca_text(xml, "MCAEpisode", d->MCAEpisode);
    append_mca_text(xml, "MCAPartitionKind", d->MCAPartitionKind);
    append_mca_text(xml, "MCAPartitionNumber", d->MCAPartitionNumber);
    append_mca_text(xml, "MCAAudioContentKind", d->MCAAudioContentKind);
    append_mca_text(xml, "MCAAudioElementKind", d->MCAAudioElementKind);
    if (auto *ch = dynamic_cast<MXF::AudioChannelLabelSubDescriptor *>(d)) {
        if (!ch->SoundfieldGroupLinkID.empty()) {
            ch->SoundfieldGroupLinkID.const_get().EncodeHex(buf, sizeof(buf));
            xml += "                    <r1:SoundfieldGroupLinkID>urn:uuid:"; xml += buf;
            xml += "</r1:SoundfieldGroupLinkID>\n";
        }
    }
    xml += "                  </r0:"; xml += elementName; xml += ">\n";
}

// Dispatches one sub-descriptor to its element name. Returns false for an
// object that is neither kind, so a caller can tell "nothing to mirror" from
// "mirrored nothing".
static bool append_mca_object(std::string &xml, MXF::InterchangeObject *obj)
{
    if (auto *sf = dynamic_cast<MXF::SoundfieldGroupLabelSubDescriptor *>(obj)) {
        append_mca_element(xml, sf, "SoundfieldGroupLabelSubDescriptor");
        return true;
    }
    if (auto *ch = dynamic_cast<MXF::AudioChannelLabelSubDescriptor *>(obj)) {
        append_mca_element(xml, ch, "AudioChannelLabelSubDescriptor");
        return true;
    }
    return false;
}

static bool copy_out_xml(const std::string &xml, char *xmlOut, int xmlCap,
                         char *errOut, int errCap)
{
    if (!xmlOut || xmlCap <= 0) return true;
    if ((int)xml.size() + 1 > xmlCap) {
        if (errOut && errCap > 0)
            snprintf(errOut, (size_t)errCap,
                     "MCA metadata is %zu bytes, buffer is %d", xml.size(), xmlCap);
        return false;
    }
    memcpy(xmlOut, xml.c_str(), xml.size() + 1);
    return true;
}

static bool relay_mca_labels(MXF::OP1aHeader &srcHeader, MXF::OP1aHeader &dstHeader,
                             MXF::WaveAudioDescriptor *wav,
                             char *xmlOut, int xmlCap,
                             char *errOut, int errCap)
{
    // A rewrap of an already-labelled file (a conformant Bv2.1 16-channel
    // track) must carry the source's MCA sub-descriptors, not demand a fresh
    // routing: the labels describe the mix, and they are already right.
    // Clone preserves every property — MCAChannelID, the link ids tying a
    // channel to its soundfield group. Serialise AFTER adoption: the header
    // assigns the InstanceUID it is adopted under, and the CPL's §8.6.4
    // mirror must name the ids actually in the file.
    const Dictionary *dict = &DefaultSMPTEDict();
    std::string xml;
    bool any = false;
    for (MDD_t kind : { MDD_SoundfieldGroupLabelSubDescriptor,
                        MDD_AudioChannelLabelSubDescriptor }) {
        std::list<MXF::InterchangeObject*> objs;
        srcHeader.GetMDObjectsByType(dict->ul(kind), objs);
        for (auto *obj : objs) {
            MXF::InterchangeObject *copy = obj->Clone();
            if (!copy) continue;
            dstHeader.AddChildObject(copy);            // header takes ownership
            wav->SubDescriptors.push_back(copy->InstanceUID);
            any = true;
            append_mca_object(xml, copy);
        }
    }
    if (!any) return false;   // source carries no MCA labels — caller falls back
    return copy_out_xml(xml, xmlOut, xmlCap, errOut, errCap);
}

static bool header_has_mca_labels(MXF::OP1aHeader &header)
{
    const Dictionary *dict = &DefaultSMPTEDict();
    for (MDD_t kind : { MDD_SoundfieldGroupLabelSubDescriptor,
                        MDD_AudioChannelLabelSubDescriptor }) {
        std::list<MXF::InterchangeObject*> objs;
        header.GetMDObjectsByType(dict->ul(kind), objs);
        if (!objs.empty()) return true;
    }
    return false;
}

// Resolve the "auto-optional" sentinel — see `DCPAudioRouting.exportConfig`.
//
// ISDCF Doc 4 wants Configuration 4 + MCA labels on new work and ClairMeta
// warns on every other assignment, so a plain SMPTE package asks for labelling
// too. But RDD 52 §10.3.1 only *binds* Bv2.1: where "auto" must fail the export
// on a channel count with no standard bed, "auto-optional" must leave the file
// alone and let it keep its ST 429-2 configuration. A 7-channel or 12-channel
// deliverable that used to export has to keep exporting.
//
// Resolving here rather than inside `attach_mca_labels` keeps the sentinel out
// of the ChannelFormat decision: by the time anything reads `mcaConfig` it is
// either a real request (labels attached, Configuration 4) or nothing at all.
static const char *resolve_optional_mca(const char *mcaConfig,
                                        unsigned int channelCount,
                                        MXF::OP1aHeader *srcHeader)
{
    if (!mcaConfig || strcmp(mcaConfig, "auto-optional") != 0) return mcaConfig;
    // An already-labelled source is relayed whatever its width — the labels
    // describe the mix and are right by construction.
    if (srcHeader && header_has_mca_labels(*srcHeader)) return "auto";
    return default_mca_for_channels(channelCount) ? "auto" : nullptr;
}

static bool attach_mca_labels(MXF::OP1aHeader &header, const char *mcaConfig,
                              unsigned int channelCount,
                              char *xmlOut, int xmlCap,
                              char *errOut, int errCap,
                              MXF::OP1aHeader *srcHeader = nullptr)
{
    if (!mcaConfig || !*mcaConfig) return true;   // labelling not requested

    // "auto": the project has no explicit routing, but the profile requires
    // labelling. A rewrap of an already-labelled file relays the source's
    // sub-descriptors — they are right by construction, and a channel count
    // with no standard default (16) used to fail the whole export here.
    // An unlabelled source falls back to the standard bed for its count.
    if (strcmp(mcaConfig, "auto") == 0) {
        if (srcHeader) {
            const Dictionary *dict = &DefaultSMPTEDict();
            MXF::InterchangeObject *descObj = nullptr;
            MXF::WaveAudioDescriptor *wav = nullptr;
            if (ASDCP_SUCCESS(header.GetMDObjectByType(dict->ul(MDD_WaveAudioDescriptor), &descObj)))
                wav = dynamic_cast<MXF::WaveAudioDescriptor *>(descObj);
            if (wav && relay_mca_labels(*srcHeader, header, wav, xmlOut, xmlCap, errOut, errCap))
                return true;
        }
        mcaConfig = default_mca_for_channels(channelCount);
        if (!mcaConfig) {
            if (errOut && errCap > 0)
                snprintf(errOut, (size_t)errCap,
                         "no standard layout for %u channels — set the audio routing",
                         channelCount);
            return false;
        }
    }

    const Dictionary *dict = &DefaultSMPTEDict();
    MXF::ASDCP_MCAConfigParser parser(dict);
    if (!parser.DecodeString(std::string(mcaConfig), "en-US")) {
        if (errOut && errCap > 0)
            snprintf(errOut, (size_t)errCap,
                     "MCA configuration not understood: %s", mcaConfig);
        return false;
    }

    MXF::InterchangeObject *descObj = nullptr;
    if (ASDCP_FAILURE(header.GetMDObjectByType(dict->ul(MDD_WaveAudioDescriptor),
                                               &descObj))) {
        if (errOut && errCap > 0)
            snprintf(errOut, (size_t)errCap, "no WaveAudioDescriptor to label");
        return false;
    }
    MXF::WaveAudioDescriptor *wav =
        dynamic_cast<MXF::WaveAudioDescriptor *>(descObj);
    if (!wav) {
        if (errOut && errCap > 0)
            snprintf(errOut, (size_t)errCap, "sound descriptor has an unexpected type");
        return false;
    }

    // RDD 52 §8.6.4: the CPL carries the Reg-XML of these same objects, in a
    // choice of SoundfieldGroupLabelSubDescriptor | AudioChannelLabelSubDescriptor.
    std::string xml;
    for (auto it = parser.begin(); it != parser.end(); ++it) {
        // Adopt FIRST: InstanceUID is assigned when the header takes the
        // object, so serialising before this records an all-zero id and the
        // CPL then references sub-descriptors that do not exist in the file.
        header.AddChildObject(*it);                     // header takes ownership
        wav->SubDescriptors.push_back((*it)->InstanceUID);
        append_mca_object(xml, *it);
    }
    // Ownership moved to the header; clearing stops the parser's destructor
    // deleting objects the header now owns.
    parser.clear();

    return copy_out_xml(xml, xmlOut, xmlCap, errOut, errCap);
}

// A C++ exception must not cross into Swift: one that escapes an
// `extern "C"` function ends the app in std::terminate. asdcplib, the
// standard library and the allocations here can all throw — std::bad_alloc
// for a size a crafted file states — so every entry point below runs its body
// through this, and a throw becomes the entry point's ordinary failure with
// errOut filled (security review 2026-12-02, L-1). On the 64-bit Objective-C
// runtime `catch (...)` also catches an NSException.
template <typename Body>
static int guarded(char *errOut, int errCap, int failure, Body &&body) noexcept
{
    try {
        return body();
    } catch (const std::bad_alloc &) {
        if (errOut && errCap > 0) snprintf(errOut, (size_t)errCap, "out of memory");
    } catch (const std::exception &e) {
        if (errOut && errCap > 0) snprintf(errOut, (size_t)errCap, "internal error: %s", e.what());
    } catch (...) {
        if (errOut && errCap > 0) snprintf(errOut, (size_t)errCap, "internal error");
    }
    return failure;
}

static void fill_error(char *errOut, int errCap, const char *what, const Kumu::Result_t &r)
{
    if (errOut && errCap > 0) {
        snprintf(errOut, (size_t)errCap, "%s: %s", what, r.Label());
    }
}

static bool decode_uuid(const char *str, byte_t *out16)
{
    if (!str) return false;
    Kumu::UUID id;
    if (!id.DecodeHex(str)) return false;
    memcpy(out16, id.Value(), Kumu::UUID_Length);
    return true;
}

// The MXF header-metadata Identification set: who wrote this essence.
//
// This is the single funnel for every writer path in this file, so one edit
// covers every MXF the app produces. Nothing in the app displays it — only a
// third-party tool dumping the header does — which is how it went unnoticed
// that `ProductName` said "AlphaSub DCP" in packages authored by AlphaDCP and
// `ProductVersion` was frozen at the literal "1.0" on every build ever shipped.
//
// Read from the running bundle for the same reason `DCPCreator` is: a version
// bump in the plist must be the only edit a release needs. The two must agree
// — the CPL's <Creator> and this Identification describe one fact — which is
// what `DCPCreatorTests.testMXFIdentificationMatchesTheCPLCreator` pins.
static void default_writer_info(WriterInfo &info)
{
    Kumu::GenRandomUUID(info.AssetUUID);
    Kumu::GenRandomUUID(info.ProductUUID);

    NSBundle *bundle = [NSBundle mainBundle];
    NSString *version = [bundle objectForInfoDictionaryKey:@"CFBundleShortVersionString"];
    BOOL isDCP = [[bundle bundleIdentifier] isEqualToString:@"be.cobaltfilms.alphadcp"];

    info.CompanyName = "Cobalt Films";
    info.ProductName = isDCP ? "AlphaDCP" : "AlphaSub";
    info.ProductVersion = version ? [version UTF8String] : "";
    info.LabelSetType = LS_MXF_SMPTE;
}

// Decode 32 hex chars into 16 bytes. Returns false on bad input.
static bool decode_key_hex(const char *hex, byte_t *out16) {
    if (!hex || strlen(hex) != 32) return false;
    for (int i = 0; i < 16; ++i) {
        unsigned v;
        if (sscanf(hex + i*2, "%2x", &v) != 1) return false;
        out16[i] = (byte_t)v;
    }
    return true;
}

// Configures WriterInfo for encryption and builds AES + HMAC contexts.
static bool setup_crypto(const ASDCPBCrypto *crypto, WriterInfo &info,
                         AESEncContext **encOut, HMACContext **hmacOut,
                         char *errOut, int errCap) {
    *encOut = nullptr; *hmacOut = nullptr;
    if (!crypto) return true;

    byte_t key[16];
    if (!decode_key_hex(crypto->keyHex, key)) {
        if (errOut && errCap > 0) snprintf(errOut, (size_t)errCap, "bad content key");
        return false;
    }
    info.EncryptedEssence = true;
    info.UsesHMAC = true;
    if (!decode_uuid(crypto->keyIdUUID, info.CryptographicKeyID) ||
        !decode_uuid(crypto->contextIdUUID, info.ContextID)) {
        if (errOut && errCap > 0) snprintf(errOut, (size_t)errCap, "bad key/context UUID");
        return false;
    }

    AESEncContext *enc = new AESEncContext;
    if (ASDCP_FAILURE(enc->InitKey(key))) {
        delete enc; if (errOut && errCap > 0) snprintf(errOut, (size_t)errCap, "AES init failed");
        return false;
    }
    byte_t iv[CBC_BLOCK_SIZE];
    Kumu::FortunaRNG rng;
    rng.FillRandom(iv, CBC_BLOCK_SIZE);
    enc->SetIVec(iv);

    HMACContext *hmac = new HMACContext;
    if (ASDCP_FAILURE(hmac->InitKey(key, info.LabelSetType))) {
        delete enc; delete hmac;
        if (errOut && errCap > 0) snprintf(errOut, (size_t)errCap, "HMAC init failed");
        return false;
    }
    *encOut = enc; *hmacOut = hmac;
    return true;
}

/// Builds the read-side decryption context for an ENCRYPTED source track file.
///
/// Returns false only on a real fault (missing or malformed key for a file
/// that needs one); a plaintext source succeeds with both contexts left null.
///
/// The HMAC context is built from the same key and the SOURCE's label set,
/// exactly as asdcp-unwrap does: an integrity-packed file whose MIC is not
/// checked would read as valid essence no matter how corrupt it is.
template <typename ReaderT>
static bool setup_decrypt(ReaderT &reader, const char *sourceKeyHex,
                          AESDecContext **decOut, HMACContext **hmacOut,
                          char *errOut, int errCap) {
    *decOut = nullptr; *hmacOut = nullptr;

    WriterInfo srcInfo;
    if (ASDCP_FAILURE(reader.FillWriterInfo(srcInfo))) return true;
    if (!srcInfo.EncryptedEssence) return true;

    byte_t key[16];
    if (!sourceKeyHex || !*sourceKeyHex || !decode_key_hex(sourceKeyHex, key)) {
        if (errOut && errCap > 0)
            snprintf(errOut, (size_t)errCap,
                     "the source track file is encrypted and its content key is missing");
        return false;
    }

    AESDecContext *dec = new AESDecContext;
    if (ASDCP_FAILURE(dec->InitKey(key))) {
        delete dec;
        if (errOut && errCap > 0) snprintf(errOut, (size_t)errCap, "AES init failed for the source key");
        return false;
    }
    HMACContext *hmac = nullptr;
    if (srcInfo.UsesHMAC) {
        hmac = new HMACContext;
        if (ASDCP_FAILURE(hmac->InitKey(key, srcInfo.LabelSetType))) {
            delete dec; delete hmac;
            if (errOut && errCap > 0) snprintf(errOut, (size_t)errCap, "HMAC init failed for the source key");
            return false;
        }
    }
    *decOut = dec; *hmacOut = hmac;
    return true;
}

extern "C"
int asdcpb_random_key_hex(char *keyHexOut, int cap)
{
    return guarded(nullptr, 0, 1, [&]() -> int {
    if (!keyHexOut || cap < 33) return 1;
    byte_t key[16];
    Kumu::FortunaRNG rng;
    rng.FillRandom(key, 16);
    for (int i = 0; i < 16; ++i) snprintf(keyHexOut + i*2, 3, "%02x", key[i]);
    keyHexOut[32] = 0;
    return 0;
    });
}

int asdcpb_read_timed_text_namespace(const char *inPath,
                                     char *nsOut, int nsCap,
                                     char *errOut, int errCap)
{
    return guarded(errOut, errCap, 1, [&]() -> int {
    if (!inPath || !nsOut || nsCap < 1) return 1;
    Kumu::FileReaderFactory factory;
    TimedText::MXFReader reader(factory);
    Kumu::Result_t result = reader.OpenRead(inPath);
    if (ASDCP_FAILURE(result)) { fill_error(errOut, errCap, "OpenRead", result); return 1; }
    TimedText::TimedTextDescriptor desc;
    result = reader.FillTimedTextDescriptor(desc);
    if (ASDCP_FAILURE(result)) { fill_error(errOut, errCap, "FillTimedTextDescriptor", result); return 1; }
    snprintf(nsOut, (size_t)nsCap, "%s", desc.NamespaceName.c_str());
    return 0;
    });
}

int asdcpb_read_mxf_asset_uuid(const char *inPath,
                               char *uuidOut, int uuidCap,
                               char *errOut, int errCap)
{
    return guarded(errOut, errCap, 1, [&]() -> int {
    if (!inPath || !uuidOut || uuidCap < 37) return 1;
    Kumu::FileReaderFactory factory;
    // Any essence type will do; TimedText covers subtitle MXFs.
    EssenceType_t type = ESS_UNKNOWN;
    Kumu::Result_t result = ASDCP::EssenceType(inPath, type, factory);
    if (ASDCP_FAILURE(result)) { fill_error(errOut, errCap, "EssenceType", result); return 1; }

    WriterInfo info;
    if (type == ESS_TIMED_TEXT) {
        TimedText::MXFReader r(factory);
        result = r.OpenRead(inPath);
        if (ASDCP_SUCCESS(result)) result = r.FillWriterInfo(info);
    } else if (type == ESS_PCM_24b_48k || type == ESS_PCM_24b_96k) {
        PCM::MXFReader r(factory);
        result = r.OpenRead(inPath);
        if (ASDCP_SUCCESS(result)) result = r.FillWriterInfo(info);
    } else {
        JP2K::MXFReader r(factory);
        result = r.OpenRead(inPath);
        if (ASDCP_SUCCESS(result)) result = r.FillWriterInfo(info);
    }
    if (ASDCP_FAILURE(result)) { fill_error(errOut, errCap, "FillWriterInfo", result); return 1; }

    char buf[64];
    Kumu::UUID(info.AssetUUID).EncodeHex(buf, sizeof(buf));
    // Normalize to pure lowercase hex, then hyphenate 8-4-4-4-12.
    std::string hex;
    for (const char *p = buf; *p; ++p) {
        if (isxdigit((unsigned char)*p)) hex += (char)tolower(*p);
    }
    if (hex.size() >= 32) {
        snprintf(uuidOut, (size_t)uuidCap, "%.8s-%.4s-%.4s-%.4s-%.12s",
                 hex.c_str(), hex.c_str()+8, hex.c_str()+12, hex.c_str()+16, hex.c_str()+20);
    } else {
        snprintf(uuidOut, (size_t)uuidCap, "%s", hex.c_str());
    }
    return 0;
    });
}

int asdcpb_read_timed_text(const char *inPath,
                           char *xmlOut, int xmlCap,
                           char *errOut, int errCap)
{
    return guarded(errOut, errCap, 1, [&]() -> int {
    if (!inPath || !xmlOut || xmlCap < 1) return 1;
    Kumu::FileReaderFactory factory;
    TimedText::MXFReader reader(factory);
    Kumu::Result_t result = reader.OpenRead(inPath);
    if (ASDCP_FAILURE(result)) { fill_error(errOut, errCap, "OpenRead", result); return 1; }
    // This is EXACTLY EasyDCP's path: read the descriptor, then extract the
    // main timed-text XML document.
    TimedText::TimedTextDescriptor desc;
    result = reader.FillTimedTextDescriptor(desc);
    if (ASDCP_FAILURE(result)) { fill_error(errOut, errCap, "FillTimedTextDescriptor", result); return 1; }
    std::string xml;
    result = reader.ReadTimedTextResource(xml);
    if (ASDCP_FAILURE(result)) { fill_error(errOut, errCap, "ReadTimedTextResource", result); return 1; }
    snprintf(xmlOut, (size_t)xmlCap, "%s", xml.c_str());
    return 0;
    });
}

int asdcpb_extract_timed_text_resources(const char *inPath,
                                        const char *uuidsCSV,
                                        const char *outDir,
                                        char *errOut, int errCap)
{
    return guarded(errOut, errCap, 1, [&]() -> int {
    if (!inPath || !uuidsCSV || !outDir) return 1;
    auto fail = [&](const std::string &msg) {
        if (errOut && errCap > 0) snprintf(errOut, (size_t)errCap, "%s", msg.c_str());
        return 1;
    };
    Kumu::FileReaderFactory factory;
    TimedText::MXFReader reader(factory);
    Kumu::Result_t result = reader.OpenRead(inPath);
    if (ASDCP_FAILURE(result)) { fill_error(errOut, errCap, "OpenRead", result); return 1; }

    // asdcplib resolves each ID the way a player does: the descriptor's
    // resource list binds an AncillaryResourceID to its stream, whatever
    // order the partitions happen to be in. A font can run to megabytes
    // (CJK); MXFKLVReader draws the same 64 MB line.
    TimedText::FrameBuffer buffer(64 * 1024 * 1024);
    std::string list(uuidsCSV);
    size_t start = 0;
    while (start <= list.size()) {
        size_t comma = list.find(',', start);
        std::string token = list.substr(start, comma == std::string::npos ? std::string::npos : comma - start);
        start = (comma == std::string::npos) ? list.size() + 1 : comma + 1;
        std::string hex;
        for (char c : token) if (isxdigit((unsigned char)c)) hex += (char)tolower((unsigned char)c);
        if (hex.empty()) continue;
        Kumu::UUID id;
        if (hex.size() != 32 || !id.DecodeHex(hex.c_str())) return fail("not a UUID: " + token);
        result = reader.ReadAncillaryResource(id.Value(), buffer);
        if (ASDCP_FAILURE(result)) {
            fill_error(errOut, errCap, ("ReadAncillaryResource " + token).c_str(), result);
            return 1;
        }
        std::string path = std::string(outDir) + "/" + hex;
        FILE *f = fopen(path.c_str(), "wb");
        if (!f) return fail("cannot write " + path);
        size_t written = fwrite(buffer.RoData(), 1, buffer.Size(), f);
        fclose(f);
        if (written != buffer.Size()) return fail("short write " + path);
    }
    return 0;
    });
}

int asdcpb_write_timed_text(const char *xmlUTF8,
                            ASDCPBTimedTextInfo ttinfo,
                            const ASDCPBAncillary *ancillaries,
                            int ancillaryCount,
                            const char *outPath,
                            const ASDCPBCrypto *crypto,
                            char *errOut, int errCap)
{
    return guarded(errOut, errCap, 1, [&]() -> int {
    if (!xmlUTF8 || !outPath) return 1;

    TimedText::TimedTextDescriptor descriptor;
    descriptor.EditRate = Rational(ttinfo.editRateNum, ttinfo.editRateDen);
    descriptor.ContainerDuration = ttinfo.containerDuration;
    descriptor.NamespaceName = ttinfo.namespaceName ? ttinfo.namespaceName : "";
    descriptor.EncodingName = "UTF-8";
    if (ttinfo.languageTag) descriptor.RFC5646LanguageTagList = ttinfo.languageTag;
    // The descriptor's ResourceID links to the XML document's <Id> (ST 429-5).
    // It is deliberately NOT the MXF track-file id: identical values trip
    // ClairMeta's Dolby pre-2.8.18 warning.
    const char *resourceUUID = (ttinfo.resourceUUID && *ttinfo.resourceUUID)
        ? ttinfo.resourceUUID : ttinfo.assetUUID;
    if (!decode_uuid(resourceUUID, descriptor.AssetID)) {
        if (errOut && errCap > 0) snprintf(errOut, (size_t)errCap, "bad resource UUID");
        return 1;
    }
    for (int i = 0; i < ancillaryCount; ++i) {
        TimedText::TimedTextResourceDescriptor rd;
        if (!decode_uuid(ancillaries[i].uuid, rd.ResourceID)) {
            if (errOut && errCap > 0) snprintf(errOut, (size_t)errCap, "bad resource UUID");
            return 1;
        }
        rd.Type = ancillaries[i].isPNG ? TimedText::MT_PNG : TimedText::MT_OPENTYPE;
        descriptor.ResourceList.push_back(rd);
    }

    WriterInfo info;
    default_writer_info(info);
    // The MXF track-file id (AssetUUID) MUST equal the id the CPL/ASSETMAP
    // reference — otherwise EasyDCP can't associate the MXF with the reel and
    // reports "No subtitle document for track file available".
    if (!decode_uuid(ttinfo.assetUUID, info.AssetUUID)) {
        if (errOut && errCap > 0) snprintf(errOut, (size_t)errCap, "bad asset UUID");
        return 1;
    }
    AESEncContext *enc = nullptr; HMACContext *hmac = nullptr;
    if (!setup_crypto(crypto, info, &enc, &hmac, errOut, errCap)) return 1;

    TimedText::MXFWriter writer;
    Kumu::Result_t result = writer.OpenWrite(outPath, info, descriptor);
    if (ASDCP_FAILURE(result)) { delete enc; delete hmac; fill_error(errOut, errCap, "OpenWrite", result); return 1; }

    result = writer.WriteTimedTextResource(std::string(xmlUTF8), enc, hmac);
    if (ASDCP_FAILURE(result)) { delete enc; delete hmac; fill_error(errOut, errCap, "WriteTimedTextResource", result); return 1; }

    for (int i = 0; i < ancillaryCount; ++i) {
        Kumu::fsize_t size = 0;
        Kumu::FileReader reader;
        result = reader.OpenRead(ancillaries[i].path);
        if (ASDCP_FAILURE(result)) { fill_error(errOut, errCap, "font OpenRead", result); return 1; }
        size = reader.Size();

        TimedText::FrameBuffer buffer((ui32_t)size);
        ui32_t read = 0;
        result = reader.Read(buffer.Data(), (ui32_t)size, &read);
        if (ASDCP_FAILURE(result)) { fill_error(errOut, errCap, "font Read", result); return 1; }
        buffer.Size(read);
        byte_t rid[Kumu::UUID_Length];
        decode_uuid(ancillaries[i].uuid, rid);
        buffer.AssetID(rid);
        buffer.MIMEType(ancillaries[i].isPNG ? "image/png" : "application/x-font-opentype");

        result = writer.WriteAncillaryResource(buffer, enc, hmac);
        if (ASDCP_FAILURE(result)) { delete enc; delete hmac; fill_error(errOut, errCap, "WriteAncillaryResource", result); return 1; }
    }

    result = writer.Finalize();
    delete enc; delete hmac;
    if (ASDCP_FAILURE(result)) { fill_error(errOut, errCap, "Finalize", result); return 1; }
    return 0;
    });
}

// The ST 429-2 Annex A ChannelAssignment for a channel count, used only when
// nothing better is known. A DCP sound track file must declare one: easyDCP
// fails an unlabelled file outright with "Audio Channel Format (Not Labeled)
// not supported by specification", so "say nothing" is never a safe default.
//
// Eight channels are read as 7.1 DS rather than 7.1 SDDS. Both are eight
// channels and the essence cannot tell them apart, but DS is what a modern
// mix stage delivers and what "71" means in an ISDCF name; a caller that knows
// otherwise passes the configuration explicitly.
static PCM::ChannelFormat_t channel_format_for_count(unsigned int channels)
{
    switch (channels) {
    case 6:  return PCM::CF_CFG_1;   // 5.1
    case 7:  return PCM::CF_CFG_2;   // 6.1
    case 8:  return PCM::CF_CFG_5;   // 7.1 DS
    // 1, 2 and the 16-channel Bv2.1 container have no plain-429-2
    // configuration of their own; they are labelled by MCA (Configuration 4)
    // or left as the source had them.
    default: return PCM::CF_NONE;
    }
}

// InterOp carries no ST 429-2 channel assignment. The ChannelAssignment ULs
// are SMPTE 429-2 labels; asdcp-wrap's own help says "Default is no label
// (valid for Interop only)". Writing the layout's configuration into an
// InterOp file made ClairMeta warn "Detected channel assignments '5.1 with
// optional HI/VI', but expected 'Wild Track Format'" on every InterOp package
// made with default settings. An explicit request (an operator who picked
// Wild Track) is still honoured.
static inline void interop_channel_format(PCM::AudioDescriptor &d, int useInterOpLabels,
                                          int requested)
{
    if (!useInterOpLabels) return;
    const bool explicitRequest = requested > PCM::CF_NONE && requested < PCM::CF_MAXIMUM;
    d.ChannelFormat = explicitRequest ? (PCM::ChannelFormat_t)requested : PCM::CF_NONE;
}
template <typename T>
static inline void interop_channel_format(T &, int, int) {}

int asdcpb_write_pcm_silence(const char *outPath,
                             const char *assetUUID,
                             int channels,
                             int editRateNum, int editRateDen,
                             unsigned int durationFrames,
                             int useInterOpLabels,
                             const ASDCPBCrypto *crypto,
                             const char *mcaConfig,
                             int channelConfig,
                             char *mcaXmlOut, int mcaXmlCap,
                             char *errOut, int errCap)
{
    return guarded(errOut, errCap, 1, [&]() -> int {
    if (!outPath || channels < 1) return 1;
    // No source to relay from: a generated silent track is labelled only if
    // its width has a standard bed.
    mcaConfig = resolve_optional_mca(mcaConfig, (unsigned int)channels, nullptr);
    const bool labelled = mcaConfig && *mcaConfig;

    PCM::AudioDescriptor descriptor;
    memset(&descriptor, 0, sizeof(descriptor));
    descriptor.EditRate = Rational(editRateNum, editRateDen);
    descriptor.AudioSamplingRate = Rational(48000, 1);
    descriptor.Locked = 0;
    descriptor.ChannelCount = (ui32_t)channels;
    descriptor.QuantizationBits = 24;
    descriptor.BlockAlign = (ui32_t)(3 * channels);
    descriptor.AvgBps = 48000 * 3 * (ui32_t)channels;
    descriptor.LinkedTrackID = 1;
    descriptor.ContainerDuration = durationFrames;
    // Configuration 4 is only honest alongside the labels; without them a
    // validator reads "layout described by MCA" and finds none. Without
    // labels the file still has to declare *something* — an unlabelled sound
    // track file is rejected outright — so fall back to the caller's explicit
    // configuration, then to the one the channel count implies.
    //
    // With labels, the caller still chooses: Configuration 4 is RDD 52's
    // pairing (§10.3.1 + footnote 4) and is not specified for a plain
    // ST 429-2 package, which declares Configuration 6 (Annex A.2.2) instead.
    // Same rule as `set_channel_format_if_pcm`, which is the rewrap path.
    if (channelConfig > PCM::CF_NONE && channelConfig < PCM::CF_MAXIMUM) {
        descriptor.ChannelFormat = (PCM::ChannelFormat_t)channelConfig;
    } else if (labelled) {
        descriptor.ChannelFormat = PCM::CF_CFG_4;
    } else {
        descriptor.ChannelFormat = channel_format_for_count((ui32_t)channels);
    }
    interop_channel_format(descriptor, useInterOpLabels, channelConfig);

    WriterInfo info;
    default_writer_info(info);
    if (useInterOpLabels) info.LabelSetType = LS_MXF_INTEROP;
    // Track-file id must match the CPL/ASSETMAP reference (see write_timed_text).
    if (assetUUID && *assetUUID && !decode_uuid(assetUUID, info.AssetUUID)) {
        if (errOut && errCap > 0) snprintf(errOut, (size_t)errCap, "bad asset UUID");
        return 1;
    }
    AESEncContext *enc = nullptr; HMACContext *hmac = nullptr;
    if (!setup_crypto(crypto, info, &enc, &hmac, errOut, errCap)) return 1;

    PCM::MXFWriter writer;
    Kumu::Result_t result = writer.OpenWrite(outPath, info, descriptor);
    if (ASDCP_FAILURE(result)) { delete enc; delete hmac; fill_error(errOut, errCap, "OpenWrite", result); return 1; }

    if (labelled && !attach_mca_labels(writer.OP1aHeader(), mcaConfig,
                                       (unsigned int)channels,
                                       mcaXmlOut, mcaXmlCap, errOut, errCap)) {
        delete enc; delete hmac; return 1;
    }

    const ui32_t frameSize = PCM::CalcFrameBufferSize(descriptor);
    PCM::FrameBuffer frame(frameSize);
    memset(frame.Data(), 0, frameSize);
    frame.Size(frameSize);

    for (unsigned int i = 0; i < durationFrames; ++i) {
        result = writer.WriteFrame(frame, enc, hmac);
        if (ASDCP_FAILURE(result)) { delete enc; delete hmac; fill_error(errOut, errCap, "WriteFrame", result); return 1; }
    }

    result = writer.Finalize();
    delete enc; delete hmac;
    if (ASDCP_FAILURE(result)) { fill_error(errOut, errCap, "Finalize", result); return 1; }
    return 0;
    });
}

// ChannelFormat only exists on the PCM descriptor; the picture path must
// compile against the same template, so the write is done through an overload
// rather than a cast.
//
// `requested` is the caller's explicit ST 429-2 configuration number (1-6), or
// 0 for "decide". Deciding means: keep what the source declared, and derive
// one from the channel count only when the source declared nothing.
//
// This used to be `d.ChannelFormat = labelled ? CF_CFG_4 : CF_NONE`, which
// **erased the source's assignment on every rewrap**. A Resolve DCP declaring
// Configuration 4 came out the far side declaring nothing, and easyDCP failed
// the composition. Configuration 4 does have to be cleared when we are not
// attaching MCA labels — it means "the layout is described by MCA labels" —
// but clearing it to *nothing* replaced one invalid file with another.
//
// LABELLING DOES NOT MEAN CONFIGURATION 4. It did here, unconditionally, and
// that shipped a plain SMPTE ST 429-2 package easyDCP fails with "Audio
// Channel Format (Wild Track Format) not supported with MCA Framework".
// Configuration 4 alongside MCA sub-descriptors is an RDD 52 construct, and
// RDD 52:2020 §10.3.2 footnote 4 says so in as many words: "This defines the
// combined usage of the Configuration 4 ChannelAssignment UL … in conjunction
// with ST 377-4 framework … **This usage is not specified in the current
// version of ST 429-2**". Outside a Bv2.1 package it therefore has no basis,
// and a labelled ST 429-2 file declares the MCA assignment (Configuration 6,
// ST 429-2 Annex A.2.2) instead. The caller states which; 4 remains the
// default because the caller that says nothing is the Bv2.1 path.
static inline void set_channel_format_if_pcm(PCM::AudioDescriptor &d,
                                             bool labelled, int requested)
{
    const bool explicitRequest = requested > PCM::CF_NONE && requested < PCM::CF_MAXIMUM;
    if (labelled) {
        d.ChannelFormat = explicitRequest ? (PCM::ChannelFormat_t)requested : PCM::CF_CFG_4;
        return;
    }
    if (explicitRequest) {
        d.ChannelFormat = (PCM::ChannelFormat_t)requested;
        return;
    }
    // The two values that cannot be kept without labels behind them:
    // Configuration 4 ("described by MCA labels" under RDD 52) and
    // Configuration 6 (the ST 377-4 MCA assignment itself).
    if (d.ChannelFormat == PCM::CF_CFG_4 || d.ChannelFormat == PCM::CF_CFG_6
        || d.ChannelFormat == PCM::CF_NONE)
        d.ChannelFormat = channel_format_for_count(d.ChannelCount);
}
template <typename T>
static inline void set_channel_format_if_pcm(T &, bool, int) {}

// JP2K::PictureDescriptor carries geometry, coding style and profile — but
// none of the colour signalling. Rewrapping therefore rebuilds the output
// descriptor with asdcplib's defaults and silently drops whatever the source
// declared: a DCDM-tagged picture comes out the far side saying something
// else, and downstream tools (and our own importer) then read the wrong
// colour space off a package we produced. Copy the fields across by hand,
// from the source header to the freshly written one.
//
// Sound and subtitle essence have no picture descriptor; the lookup fails and
// this is a no-op for them.
static void copy_picture_color_metadata(MXF::OP1aHeader &src, MXF::OP1aHeader &dst)
{
    const Dictionary *dict = &DefaultSMPTEDict();
    MXF::InterchangeObject *srcObj = nullptr;
    MXF::InterchangeObject *dstObj = nullptr;
    if (ASDCP_FAILURE(src.GetMDObjectByType(dict->ul(MDD_RGBAEssenceDescriptor), &srcObj))
        || ASDCP_FAILURE(dst.GetMDObjectByType(dict->ul(MDD_RGBAEssenceDescriptor), &dstObj)))
        return;
    MXF::RGBAEssenceDescriptor *from = dynamic_cast<MXF::RGBAEssenceDescriptor *>(srcObj);
    MXF::RGBAEssenceDescriptor *to = dynamic_cast<MXF::RGBAEssenceDescriptor *>(dstObj);
    if (!from || !to) return;

    if (!from->ColorPrimaries.empty())
        to->ColorPrimaries.set(from->ColorPrimaries.const_get());
    if (!from->TransferCharacteristic.empty())
        to->TransferCharacteristic.set(from->TransferCharacteristic.const_get());
    if (!from->CodingEquations.empty())
        to->CodingEquations.set(from->CodingEquations.const_get());
    if (!from->ComponentMaxRef.empty())
        to->ComponentMaxRef.set(from->ComponentMaxRef.const_get());
    if (!from->ComponentMinRef.empty())
        to->ComponentMinRef.set(from->ComponentMinRef.const_get());
}

// The same defect as `copy_picture_color_metadata`, on the sound side:
// `PCM::AudioDescriptor` carries ten fields, and the WaveAudioDescriptor in
// the file carries more. Rewrapping rebuilds the output from those ten, so
// everything else the source declared is silently dropped — a Resolve sound
// track file came out the far side having lost AudioRefLevel and
// ElectroSpatialFormulation, which is a rewrap quietly editing a mix's
// metadata.
//
// ChannelAssignment is deliberately NOT copied here: it is decided by
// `set_channel_format_if_pcm` before the writer opens, because Configuration 4
// is only valid alongside MCA labels we may not be carrying over.
//
// Picture and subtitle essence have no sound descriptor; the lookup fails and
// this is a no-op for them.
static void copy_sound_metadata(MXF::OP1aHeader &src, MXF::OP1aHeader &dst)
{
    const Dictionary *dict = &DefaultSMPTEDict();
    MXF::InterchangeObject *srcObj = nullptr;
    MXF::InterchangeObject *dstObj = nullptr;
    if (ASDCP_FAILURE(src.GetMDObjectByType(dict->ul(MDD_WaveAudioDescriptor), &srcObj))
        || ASDCP_FAILURE(dst.GetMDObjectByType(dict->ul(MDD_WaveAudioDescriptor), &dstObj)))
        return;
    MXF::WaveAudioDescriptor *from = dynamic_cast<MXF::WaveAudioDescriptor *>(srcObj);
    MXF::WaveAudioDescriptor *to = dynamic_cast<MXF::WaveAudioDescriptor *>(dstObj);
    if (!from || !to) return;

    if (!from->AudioRefLevel.empty())
        to->AudioRefLevel.set(from->AudioRefLevel.const_get());
    if (!from->ElectroSpatialFormulation.empty())
        to->ElectroSpatialFormulation.set(from->ElectroSpatialFormulation.const_get());
    if (!from->DialNorm.empty())
        to->DialNorm.set(from->DialNorm.const_get());
    if (!from->ReferenceAudioAlignmentLevel.empty())
        to->ReferenceAudioAlignmentLevel.set(from->ReferenceAudioAlignmentLevel.const_get());
    if (!from->ReferenceImageEditRate.empty())
        to->ReferenceImageEditRate.set(from->ReferenceImageEditRate.const_get());
    if (!from->SequenceOffset.empty())
        to->SequenceOffset.set(from->SequenceOffset.const_get());
}

template <typename ReaderT, typename WriterT, typename DescriptorT, typename BufferT>
static int rewrap_essence(const char *inPath, const char *outPath,
                          const byte_t *assetUUID, int useInterOpLabels,
                          const ASDCPBCrypto *crypto,
                          const char *sourceKeyHex,
                          const char *mcaConfig,
                          int channelConfig,
                          char *mcaXmlOut, int mcaXmlCap,
                          unsigned int channelCount,
                          ui32_t bufferSize,
                          ASDCPBProgress progress, void *ctx,
                          char *errOut, int errCap,
                          Kumu::Result_t (ReaderT::*fillDesc)(DescriptorT&) const)
{
    Kumu::FileReaderFactory factory;
    ReaderT reader(factory);
    Kumu::Result_t result = reader.OpenRead(inPath);
    if (ASDCP_FAILURE(result)) { fill_error(errOut, errCap, "OpenRead", result); return 1; }

    DescriptorT descriptor;
    result = (reader.*fillDesc)(descriptor);
    if (ASDCP_FAILURE(result)) { fill_error(errOut, errCap, "FillDescriptor", result); return 1; }

    WriterInfo info;
    default_writer_info(info);
    memcpy(info.AssetUUID, assetUUID, Kumu::UUID_Length);
    if (useInterOpLabels) info.LabelSetType = LS_MXF_INTEROP;
    AESEncContext *enc = nullptr; HMACContext *hmac = nullptr;
    if (!setup_crypto(crypto, info, &enc, &hmac, errOut, errCap)) return 1;

    // An encrypted SOURCE is decrypted on the way in. Without this the reader
    // hands back the ciphertext triplet and the rewrap dies on a buffer sized
    // for plaintext — which is what "ReadFrame: The given buffer is too small"
    // was: a mixed package (one reel replaced with plaintext essence, the rest
    // still encrypted) failing on the first encrypted reel it reached.
    AESDecContext *dec = nullptr; HMACContext *readHMAC = nullptr;
    if (!setup_decrypt(reader, sourceKeyHex, &dec, &readHMAC, errOut, errCap)) {
        delete enc; delete hmac; return 1;
    }

    // Resolve before the ChannelFormat decision reads it: "auto-optional" is a
    // request, not an answer, and only the source header and the channel count
    // can say whether it becomes one.
    mcaConfig = resolve_optional_mca(mcaConfig, channelCount, &reader.OP1aHeader());

    // The descriptor came from the SOURCE, so it already carries whatever
    // channel assignment the source declared — keep it unless we are writing
    // our own labels. See `set_channel_format_if_pcm`: erasing it here is what
    // turned a Resolve DCP's Configuration 4 into "Not Labeled".
    set_channel_format_if_pcm(descriptor, mcaConfig && *mcaConfig, channelConfig);
    interop_channel_format(descriptor, useInterOpLabels, channelConfig);

    WriterT writer;
    result = writer.OpenWrite(outPath, info, descriptor);
    if (ASDCP_FAILURE(result)) { delete enc; delete hmac; fill_error(errOut, errCap, "OpenWrite", result); return 1; }

    if (mcaConfig && *mcaConfig
        && !attach_mca_labels(writer.OP1aHeader(), mcaConfig, channelCount,
                              mcaXmlOut, mcaXmlCap, errOut, errCap,
                              &reader.OP1aHeader())) {
        delete enc; delete hmac; return 1;
    }

    copy_picture_color_metadata(reader.OP1aHeader(), writer.OP1aHeader());
    copy_sound_metadata(reader.OP1aHeader(), writer.OP1aHeader());

    // Headroom on top of the plaintext size: an encrypted read that lands here
    // with no key would otherwise be reported as a buffer fault rather than a
    // missing key, and asdcplib's own tools size their buffers generously for
    // the same reason.
    BufferT frame(bufferSize + 128);
    const ui32_t total = descriptor.ContainerDuration;
    for (ui32_t i = 0; i < total; ++i) {
        result = reader.ReadFrame(i, frame, dec, readHMAC);
        if (ASDCP_FAILURE(result)) {
            delete enc; delete hmac; delete dec; delete readHMAC;
            fill_error(errOut, errCap, "ReadFrame", result); return 1;
        }
        result = writer.WriteFrame(frame, enc, hmac);
        if (ASDCP_FAILURE(result)) {
            delete enc; delete hmac; delete dec; delete readHMAC;
            fill_error(errOut, errCap, "WriteFrame", result); return 1;
        }
        if (progress && progress(ctx, i + 1, total)) {
            delete enc; delete hmac; delete dec; delete readHMAC;
            if (errOut && errCap > 0) snprintf(errOut, (size_t)errCap, "cancelled");
            return 2;
        }
    }
    result = writer.Finalize();
    delete enc; delete hmac; delete dec; delete readHMAC;
    if (ASDCP_FAILURE(result)) { fill_error(errOut, errCap, "Finalize", result); return 1; }
    return 0;
}

// MARK: - Routed WAV → PCM essence
//
// The write path the audio routing has always described and nothing could
// produce: a project naming real WAV sources exported SILENCE, under a CPL
// whose MainSoundConfiguration described the routing. That is the same
// CPL-disagrees-with-its-essence defect the validator rejects in other
// vendors' packages.
//
// asdcplib has no WAV reader — `Wav.h` is header structs only — so this is a
// minimal RIFF parser, deliberately the same shape as `DCPWAVProbe.swift`:
// check RIFF/WAVE, walk word-aligned chunks, keep `fmt ` and `data`. It reads
// rather than converts. Anything that is not 48 kHz integer PCM at 16 or 24
// bits is refused by name, because a resampler here would be a second, worse
// ffmpeg, and a silent "close enough" in a sound master is not a kindness.

namespace {

struct WavSource {
    std::string path;
    FILE *fp = nullptr;
    long long dataOffset = 0;      // byte offset of the first sample
    long long frameCount = 0;      // samples per channel
    int channels = 0;
    int bits = 0;
    int blockAlign = 0;
    int sampleRate = 0;
    std::vector<unsigned char> buffer;   // one edit unit, interleaved

    ~WavSource() { if (fp) fclose(fp); }
    WavSource() = default;
    WavSource(const WavSource &) = delete;
    WavSource &operator=(const WavSource &) = delete;
};

static unsigned int le16(const unsigned char *p) {
    return (unsigned int)p[0] | ((unsigned int)p[1] << 8);
}

static unsigned long le32(const unsigned char *p) {
    return (unsigned long)p[0] | ((unsigned long)p[1] << 8)
         | ((unsigned long)p[2] << 16) | ((unsigned long)p[3] << 24);
}

/// Reads a WAV's format and locates its samples. Facts only — whether a DCP
/// can carry them is `validate_wav_for_dcp`'s question, so the same parse
/// serves both the writer and the "would this be accepted?" probe.
///
/// `formatTag` comes back as the EFFECTIVE code: WAVE_FORMAT_EXTENSIBLE is
/// resolved through its SubFormat GUID.
static bool parse_wav_header(WavSource &w, const char *path,
                             unsigned int &formatTag, std::string &err)
{
    w.path = path ? path : "";
    w.fp = fopen(w.path.c_str(), "rb");
    if (!w.fp) { err = w.path + ": cannot be opened"; return false; }

    unsigned char header[12];
    if (fread(header, 1, 12, w.fp) != 12
        || memcmp(header, "RIFF", 4) != 0 || memcmp(header + 8, "WAVE", 4) != 0) {
        err = w.path + ": not a RIFF/WAVE file";
        return false;
    }

    fseeko(w.fp, 0, SEEK_END);
    const long long fileSize = ftello(w.fp);
    fseeko(w.fp, 12, SEEK_SET);

    formatTag = 0;
    long long dataSize = 0;
    bool haveFmt = false, haveData = false;

    while (true) {
        unsigned char chunk[8];
        const long long here = ftello(w.fp);
        if (here + 8 > fileSize || fread(chunk, 1, 8, w.fp) != 8) break;
        const long long size = (long long)le32(chunk + 4);

        if (memcmp(chunk, "fmt ", 4) == 0 && size >= 16) {
            // A fmt chunk is 16 to 40 bytes; its size field is the file's
            // say-so, and 4 GB of it was an allocation (L6).
            if (size > 4096) break;
            std::vector<unsigned char> fmt((size_t)size);
            if (fread(fmt.data(), 1, (size_t)size, w.fp) != (size_t)size) break;
            formatTag     = le16(fmt.data());
            w.channels    = (int)le16(fmt.data() + 2);
            w.sampleRate  = (int)le32(fmt.data() + 4);
            w.blockAlign  = (int)le16(fmt.data() + 12);
            w.bits        = (int)le16(fmt.data() + 14);
            // WAVE_FORMAT_EXTENSIBLE carries the real format code in the first
            // two bytes of its SubFormat GUID. Trusting the 0xFFFE tag alone
            // would let a float file through as integer PCM — which does not
            // fail, it plays as full-scale noise in a cinema.
            if (formatTag == 0xFFFE && size >= 40) formatTag = le16(fmt.data() + 24);
            haveFmt = true;
        } else if (memcmp(chunk, "data", 4) == 0) {
            w.dataOffset = ftello(w.fp);
            // A streaming writer may leave the size at 0 or 0xFFFFFFFF; the
            // file itself is then the only truth about how much there is.
            dataSize = (size <= 0 || w.dataOffset + size > fileSize)
                ? fileSize - w.dataOffset : size;
            haveData = true;
            fseeko(w.fp, w.dataOffset + dataSize, SEEK_SET);
        } else {
            fseeko(w.fp, here + 8 + size + (size & 1), SEEK_SET);
            continue;
        }
        const long long next = here + 8 + size + (size & 1);
        if (next <= here) break;
        fseeko(w.fp, next, SEEK_SET);
    }

    if (!haveFmt || !haveData || w.channels < 1 || w.blockAlign < 1) {
        err = w.path + ": no readable fmt/data chunks";
        return false;
    }
    w.frameCount = dataSize / w.blockAlign;
    return true;
}

/// What a 429-3 sound track file can carry, checked against a parsed header.
/// Anything else is refused by name: a resampler here would be a second,
/// worse ffmpeg, and a silent "close enough" in a sound master is not a
/// kindness.
static bool validate_wav_for_dcp(const WavSource &w, unsigned int formatTag,
                                 std::string &err)
{
    if (formatTag != 1) {
        err = w.path + ": not integer PCM (format tag "
            + std::to_string(formatTag) + ") — convert it to 48 kHz 24-bit PCM first";
        return false;
    }
    if (w.sampleRate != 48000) {
        err = w.path + ": " + std::to_string(w.sampleRate)
            + " Hz — a DCP sound track file is 48 kHz";
        return false;
    }
    if (w.bits != 16 && w.bits != 24) {
        err = w.path + ": " + std::to_string(w.bits)
            + "-bit — only 16- and 24-bit integer PCM can be written without conversion";
        return false;
    }
    if (w.blockAlign < w.channels * (w.bits / 8)) {
        err = w.path + ": block align disagrees with the channel count";
        return false;
    }
    return true;
}

/// Parse + validate + keep the handle open, for the writer.
static bool open_wav(WavSource &w, const char *path, std::string &err)
{
    unsigned int formatTag = 0;
    if (!parse_wav_header(w, path, formatTag, err)) return false;
    return validate_wav_for_dcp(w, formatTag, err);
}

}  // namespace

int asdcpb_probe_wav(const char *inPath,
                     int *channelsOut, int *bitsOut, int *sampleRateOut,
                     int *formatTagOut, long long *framesOut,
                     char *errOut, int errCap)
{
    return guarded(errOut, errCap, 1, [&]() -> int {
    if (!inPath) return 1;
    WavSource w;
    unsigned int formatTag = 0;
    std::string err;
    if (!parse_wav_header(w, inPath, formatTag, err)) {
        if (errOut && errCap > 0) snprintf(errOut, (size_t)errCap, "%s", err.c_str());
        return 1;
    }
    if (channelsOut)   *channelsOut = w.channels;
    if (bitsOut)       *bitsOut = w.bits;
    if (sampleRateOut) *sampleRateOut = w.sampleRate;
    if (formatTagOut)  *formatTagOut = (int)formatTag;
    if (framesOut)     *framesOut = w.frameCount;
    return 0;
    });
}

int asdcpb_write_pcm_routed(const char *outPath,
                            const char *assetUUID,
                            const ASDCPBRoutedChannel *channels,
                            int channelCount,
                            int editRateNum, int editRateDen,
                            unsigned int durationFrames,
                            unsigned int sourceOffsetFrames,
                            int useInterOpLabels,
                            const ASDCPBCrypto *crypto,
                            const char *mcaConfig,
                            int channelConfig,
                            char *mcaXmlOut, int mcaXmlCap,
                            ASDCPBProgress progress, void *progressCtx,
                            char *errOut, int errCap)
{
    return guarded(errOut, errCap, 1, [&]() -> int {
    if (!outPath || !channels || channelCount < 1 || durationFrames < 1) {
        if (errOut && errCap > 0) snprintf(errOut, (size_t)errCap, "nothing to write");
        return 1;
    }
    if (editRateNum < 1 || editRateDen < 1) {
        if (errOut && errCap > 0) snprintf(errOut, (size_t)errCap, "bad edit rate");
        return 1;
    }

    // Open each distinct source once. An interleaved 5.1 WAV feeds six
    // container slots; reading it six times per edit unit would be six times
    // the I/O for the same bytes.
    std::vector<WavSource *> sources;
    std::vector<int> sourceOf(channelCount, -1);      // channel → source index
    std::vector<int> channelInFile(channelCount, 1);
    std::string err;
    auto cleanup = [&sources]() { for (auto *s : sources) delete s; sources.clear(); };

    for (int i = 0; i < channelCount; ++i) {
        const char *path = channels[i].wavPath;
        if (!path || !*path) continue;               // silence in this slot
        int found = -1;
        for (size_t s = 0; s < sources.size(); ++s)
            if (sources[s]->path == path) { found = (int)s; break; }
        if (found < 0) {
            WavSource *w = new WavSource();
            if (!open_wav(*w, path, err)) {
                delete w; cleanup();
                if (errOut && errCap > 0)
                    snprintf(errOut, (size_t)errCap, "%s", err.c_str());
                return 1;
            }
            sources.push_back(w);
            found = (int)sources.size() - 1;
        }
        const int ch = channels[i].channelInFile;
        if (ch < 1 || ch > sources[found]->channels) {
            // The message reads the source, so it is written BEFORE cleanup()
            // frees it (security review 2026-12-01, L9: these error paths
            // formatted from freed memory).
            if (errOut && errCap > 0)
                snprintf(errOut, (size_t)errCap, "%s: has %d channel(s), asked for channel %d",
                         sources[found]->path.c_str(), sources[found]->channels, ch);
            cleanup();
            return 1;
        }
        sourceOf[i] = found;
        channelInFile[i] = ch;
    }

    PCM::AudioDescriptor descriptor;
    memset(&descriptor, 0, sizeof(descriptor));
    descriptor.EditRate = Rational(editRateNum, editRateDen);
    descriptor.AudioSamplingRate = Rational(48000, 1);
    descriptor.Locked = 0;
    descriptor.ChannelCount = (ui32_t)channelCount;
    descriptor.QuantizationBits = 24;
    descriptor.BlockAlign = (ui32_t)(3 * channelCount);
    descriptor.AvgBps = 48000 * 3 * (ui32_t)channelCount;
    descriptor.LinkedTrackID = 1;
    descriptor.ContainerDuration = durationFrames;

    mcaConfig = resolve_optional_mca(mcaConfig, (unsigned int)channelCount, nullptr);
    const bool labelled = mcaConfig && *mcaConfig;
    // Same rule as the silence writer and the rewrap path: Configuration 4 is
    // RDD 52's pairing with MCA labels, Configuration 6 is ST 429-2's, and an
    // unlabelled file still has to declare the configuration its count implies.
    if (channelConfig > PCM::CF_NONE && channelConfig < PCM::CF_MAXIMUM) {
        descriptor.ChannelFormat = (PCM::ChannelFormat_t)channelConfig;
    } else if (labelled) {
        descriptor.ChannelFormat = PCM::CF_CFG_4;
    } else {
        descriptor.ChannelFormat = channel_format_for_count((ui32_t)channelCount);
    }
    interop_channel_format(descriptor, useInterOpLabels, channelConfig);

    // asdcplib owns the arithmetic that turns an edit rate into a sample
    // count, so take the frame size from it rather than recomputing it here
    // and disagreeing by one sample on 23.976.
    const ui32_t frameSize = PCM::CalcFrameBufferSize(descriptor);
    const ui32_t outBlockAlign = (ui32_t)(3 * channelCount);
    const ui32_t samplesPerFrame = frameSize / outBlockAlign;
    if (samplesPerFrame < 1) {
        cleanup();
        if (errOut && errCap > 0)
            snprintf(errOut, (size_t)errCap, "edit rate %d/%d yields no samples per frame",
                     editRateNum, editRateDen);
        return 1;
    }

    // Every source must reach the end of this reel. Padding a short one with
    // silence would ship sound that stops before the picture, and nothing
    // downstream compares the two.
    const long long need = (long long)sourceOffsetFrames * samplesPerFrame
                         + (long long)durationFrames * samplesPerFrame;
    for (auto *s : sources) {
        if (s->frameCount < need) {
            const double have = (double)s->frameCount / 48000.0;
            const double want = (double)need / 48000.0;
            if (errOut && errCap > 0)
                snprintf(errOut, (size_t)errCap,
                         "%s: %.2f s of audio, but this reel needs %.2f s",
                         s->path.c_str(), have, want);
            cleanup();
            return 1;
        }
        if (fseeko(s->fp, s->dataOffset
                   + (long long)sourceOffsetFrames * samplesPerFrame * s->blockAlign,
                   SEEK_SET) != 0) {
            if (errOut && errCap > 0)
                snprintf(errOut, (size_t)errCap, "%s: cannot seek to the reel start",
                         s->path.c_str());
            cleanup();
            return 1;
        }
        s->buffer.resize((size_t)samplesPerFrame * s->blockAlign);
    }

    WriterInfo info;
    default_writer_info(info);
    if (useInterOpLabels) info.LabelSetType = LS_MXF_INTEROP;
    if (assetUUID && *assetUUID && !decode_uuid(assetUUID, info.AssetUUID)) {
        cleanup();
        if (errOut && errCap > 0) snprintf(errOut, (size_t)errCap, "bad asset UUID");
        return 1;
    }
    AESEncContext *enc = nullptr; HMACContext *hmac = nullptr;
    if (!setup_crypto(crypto, info, &enc, &hmac, errOut, errCap)) { cleanup(); return 1; }

    PCM::MXFWriter writer;
    Kumu::Result_t result = writer.OpenWrite(outPath, info, descriptor);
    if (ASDCP_FAILURE(result)) {
        delete enc; delete hmac; cleanup();
        fill_error(errOut, errCap, "OpenWrite", result);
        return 1;
    }

    if (labelled && !attach_mca_labels(writer.OP1aHeader(), mcaConfig,
                                       (unsigned int)channelCount,
                                       mcaXmlOut, mcaXmlCap, errOut, errCap)) {
        delete enc; delete hmac; cleanup();
        return 1;
    }

    PCM::FrameBuffer frame(frameSize);
    frame.Size(frameSize);

    for (ui32_t f = 0; f < durationFrames; ++f) {
        unsigned char *out = frame.Data();
        memset(out, 0, frameSize);            // undecided slots are silence

        for (auto *s : sources) {
            const size_t want = s->buffer.size();
            if (fread(s->buffer.data(), 1, want, s->fp) != want) {
                if (errOut && errCap > 0)
                    snprintf(errOut, (size_t)errCap, "%s: ended early at edit unit %u",
                             s->path.c_str(), f);
                delete enc; delete hmac; cleanup();
                return 1;
            }
        }

        for (int c = 0; c < channelCount; ++c) {
            const int si = sourceOf[c];
            if (si < 0) continue;
            const WavSource *s = sources[si];
            const int bytes = s->bits / 8;
            const unsigned char *src = s->buffer.data() + (channelInFile[c] - 1) * bytes;
            unsigned char *dst = out + c * 3;
            if (s->bits == 24) {
                for (ui32_t i = 0; i < samplesPerFrame; ++i) {
                    dst[0] = src[0]; dst[1] = src[1]; dst[2] = src[2];
                    dst += outBlockAlign; src += s->blockAlign;
                }
            } else {
                // 16 → 24 is a shift, not a conversion: the sample keeps its
                // exact value in the wider container.
                for (ui32_t i = 0; i < samplesPerFrame; ++i) {
                    dst[0] = 0; dst[1] = src[0]; dst[2] = src[1];
                    dst += outBlockAlign; src += s->blockAlign;
                }
            }
        }

        result = writer.WriteFrame(frame, enc, hmac);
        if (ASDCP_FAILURE(result)) {
            delete enc; delete hmac; cleanup();
            fill_error(errOut, errCap, "WriteFrame", result);
            return 1;
        }
        if (progress && progress(progressCtx, f + 1, durationFrames)) {
            delete enc; delete hmac; cleanup();
            if (errOut && errCap > 0) snprintf(errOut, (size_t)errCap, "cancelled");
            return 2;
        }
    }

    result = writer.Finalize();
    delete enc; delete hmac; cleanup();
    if (ASDCP_FAILURE(result)) { fill_error(errOut, errCap, "Finalize", result); return 1; }
    return 0;
    });
}

// MARK: - Bounds on a PCM descriptor read from a file
//
// Every PCM size below comes from the source file's descriptor: sample width,
// channel count, edit rate. They were multiplied in 32 bits and trusted, so a
// crafted header (QuantizationBits 1073744, or an edit rate that disagrees
// with the frames actually stored) sized a buffer smaller than the copy into
// it — a heap overflow reached by widening a sound track to 16 channels
// (security review 2026-12-01, M5). Checked once, in 64 bits, before any
// buffer is sized.
static const unsigned long long kMaxPCMFrameBytes = 16ull * 1024 * 1024;

static bool checked_pcm_frame_bytes(const PCM::AudioDescriptor &d, ui32_t maxChannels,
                                    ui32_t *frameBytesOut, char *errOut, int errCap)
{
    if (d.QuantizationBits != 16 && d.QuantizationBits != 24) {
        if (errOut && errCap > 0)
            snprintf(errOut, (size_t)errCap, "unsupported sample width (%u bits)", d.QuantizationBits);
        return false;
    }
    if (d.ChannelCount < 1 || d.ChannelCount > maxChannels) {
        if (errOut && errCap > 0)
            snprintf(errOut, (size_t)errCap, "unsupported channel count (%u)", d.ChannelCount);
        return false;
    }
    if (d.EditRate.Numerator <= 0 || d.EditRate.Denominator <= 0
        || d.AudioSamplingRate.Numerator <= 0 || d.AudioSamplingRate.Denominator <= 0) {
        if (errOut && errCap > 0) snprintf(errOut, (size_t)errCap, "bad edit or sampling rate");
        return false;
    }
    const double samples = ceil(d.AudioSamplingRate.Quotient() / d.EditRate.Quotient());
    const unsigned long long bytes = (samples >= 1 && samples <= 1e7)
        ? (unsigned long long)samples * (d.QuantizationBits / 8) * d.ChannelCount : 0;
    if (bytes == 0 || bytes > kMaxPCMFrameBytes) {
        if (errOut && errCap > 0) snprintf(errOut, (size_t)errCap, "implausible PCM frame size");
        return false;
    }
    *frameBytesOut = (ui32_t)bytes;   // == PCM::CalcFrameBufferSize(d), now known to fit
    return true;
}

int asdcpb_read_pcm_frame(const char *inPath,
                          unsigned int frameIndex,
                          unsigned char *out, int outCap, int *bytesOut,
                          char *errOut, int errCap)
{
    return guarded(errOut, errCap, 1, [&]() -> int {
    if (!inPath || !out || outCap < 1) return 1;
    Kumu::FileReaderFactory factory;
    PCM::MXFReader reader(factory);
    Kumu::Result_t result = reader.OpenRead(inPath);
    if (ASDCP_FAILURE(result)) { fill_error(errOut, errCap, "OpenRead", result); return 1; }

    PCM::AudioDescriptor d;
    result = reader.FillAudioDescriptor(d);
    if (ASDCP_FAILURE(result)) { fill_error(errOut, errCap, "FillAudioDescriptor", result); return 1; }

    ui32_t frameSize = 0;
    if (!checked_pcm_frame_bytes(d, 64, &frameSize, errOut, errCap)) return 1;
    if ((unsigned long long)frameSize > (unsigned long long)outCap) {
        if (errOut && errCap > 0)
            snprintf(errOut, (size_t)errCap, "frame is %u bytes, buffer is %d", frameSize, outCap);
        return 1;
    }
    PCM::FrameBuffer frame(frameSize);
    result = reader.ReadFrame(frameIndex, frame, nullptr, nullptr);
    if (ASDCP_FAILURE(result)) { fill_error(errOut, errCap, "ReadFrame", result); return 1; }
    if (frame.Size() > frameSize || (unsigned long long)frame.Size() > (unsigned long long)outCap) {
        if (errOut && errCap > 0)
            snprintf(errOut, (size_t)errCap, "frame %u is larger than its descriptor allows", frameIndex);
        return 1;
    }

    memcpy(out, frame.RoData(), frame.Size());
    if (bytesOut) *bytesOut = (int)frame.Size();
    return 0;
    });
}

int asdcpb_probe_pcm(const char *inPath,
                     int *channelsOut, int *bitsOut, int *sampleRateOut,
                     long long *samplesOut,
                     char *errOut, int errCap)
{
    return guarded(errOut, errCap, 1, [&]() -> int {
    if (!inPath) return 1;
    Kumu::FileReaderFactory factory;
    PCM::MXFReader reader(factory);
    Kumu::Result_t result = reader.OpenRead(inPath);
    if (ASDCP_FAILURE(result)) { fill_error(errOut, errCap, "OpenRead", result); return 1; }

    PCM::AudioDescriptor d;
    result = reader.FillAudioDescriptor(d);
    if (ASDCP_FAILURE(result)) { fill_error(errOut, errCap, "FillAudioDescriptor", result); return 1; }

    if (channelsOut)   *channelsOut = (int)d.ChannelCount;
    if (bitsOut)       *bitsOut = (int)d.QuantizationBits;
    if (sampleRateOut) *sampleRateOut = (int)d.AudioSamplingRate.Quotient();
    if (samplesOut) {
        const double editRate = d.EditRate.Quotient();
        const double seconds = editRate > 0 ? (double)d.ContainerDuration / editRate : 0;
        *samplesOut = (long long)(seconds * d.AudioSamplingRate.Quotient());
    }
    return 0;
    });
}

int asdcpb_read_mca_labels(const char *inPath,
                           char *xmlOut, int xmlCap,
                           char *errOut, int errCap)
{
    return guarded(errOut, errCap, 1, [&]() -> int {
    if (!inPath) return 1;
    if (xmlOut && xmlCap > 0) xmlOut[0] = 0;

    Kumu::FileReaderFactory factory;
    PCM::MXFReader reader(factory);
    Kumu::Result_t result = reader.OpenRead(inPath);
    if (ASDCP_FAILURE(result)) { fill_error(errOut, errCap, "OpenRead", result); return 1; }

    // Read-only: no cloning, no adoption. The InstanceUIDs already in the file
    // are exactly the ids §8.6.4 wants the CPL to name, which is the whole
    // point of mirroring a track file this package does not rewrite.
    const Dictionary *dict = &DefaultSMPTEDict();
    std::string xml;
    bool any = false;
    for (MDD_t kind : { MDD_SoundfieldGroupLabelSubDescriptor,
                        MDD_AudioChannelLabelSubDescriptor }) {
        std::list<MXF::InterchangeObject*> objs;
        reader.OP1aHeader().GetMDObjectsByType(dict->ul(kind), objs);
        for (auto *obj : objs) any = append_mca_object(xml, obj) || any;
    }
    if (!any) return 2;                       // no labels to mirror, not an error
    return copy_out_xml(xml, xmlOut, xmlCap, errOut, errCap) ? 0 : 1;
    });
}

int asdcpb_mca_mirror_of_populated_descriptors(char *xmlOut, int xmlCap,
                                               char *errOut, int errCap)
{
    return guarded(errOut, errCap, 1, [&]() -> int {
    const Dictionary *dict = &DefaultSMPTEDict();
    std::string xml;

    // Every property ST 377-4 puts on an MCA sub-descriptor, each with a value
    // naming itself. The mirror is only a mirror if all of them come back out:
    // asdcplib's own config parser sets four of them, so a synthetic MXF cannot
    // tell a field-complete serialiser from one that silently drops MCATitle —
    // which is the bug that shipped.
    MXF::SoundfieldGroupLabelSubDescriptor sg(dict);
    sg.InstanceUID = Kumu::UUID();
    sg.MCALinkID = Kumu::UUID();
    sg.MCATagSymbol = "sg51";
    sg.MCATagName.set("5.1");
    sg.RFC5646SpokenLanguage.set("it");
    sg.MCATitle.set("MCATitle");
    sg.MCATitleVersion.set("MCATitleVersion");
    sg.MCATitleSubVersion.set("MCATitleSubVersion");
    sg.MCAEpisode.set("MCAEpisode");
    sg.MCAPartitionKind.set("MCAPartitionKind");
    sg.MCAPartitionNumber.set("MCAPartitionNumber");
    sg.MCAAudioContentKind.set("MCAAudioContentKind");
    sg.MCAAudioElementKind.set("MCAAudioElementKind");
    append_mca_element(xml, &sg, "SoundfieldGroupLabelSubDescriptor");

    MXF::AudioChannelLabelSubDescriptor ch(dict);
    ch.InstanceUID = Kumu::UUID();
    ch.MCALinkID = Kumu::UUID();
    ch.MCATagSymbol = "chC";
    ch.MCATagName.set("Center");
    ch.MCAChannelID.set(3);
    ch.RFC5646SpokenLanguage.set("it");
    ch.MCATitle.set("MCATitle");
    ch.SoundfieldGroupLinkID.set(sg.MCALinkID);
    append_mca_element(xml, &ch, "AudioChannelLabelSubDescriptor");

    return copy_out_xml(xml, xmlOut, xmlCap, errOut, errCap) ? 0 : 1;
    });
}

// MARK: - Widening a sound container to the RDD 52 Table 3 layout

int asdcpb_relay_pcm_channels(const char *inPath,
                              const char *outPath,
                              const char *newAssetUUID,
                              int targetChannels,
                              int useInterOpLabels,
                              const ASDCPBCrypto *crypto,
                              const char *sourceKeyHex,
                              const char *mcaConfig,
                              char *mcaXmlOut, int mcaXmlCap,
                              ASDCPBProgress progress, void *progressCtx,
                              char *errOut, int errCap)
{
    return guarded(errOut, errCap, 1, [&]() -> int {
    if (!inPath || !outPath || targetChannels < 1) return 1;

    Kumu::FileReaderFactory factory;
    PCM::MXFReader reader(factory);
    Kumu::Result_t result = reader.OpenRead(inPath);
    if (ASDCP_FAILURE(result)) { fill_error(errOut, errCap, "OpenRead", result); return 1; }

    PCM::AudioDescriptor src;
    result = reader.FillAudioDescriptor(src);
    if (ASDCP_FAILURE(result)) { fill_error(errOut, errCap, "FillAudioDescriptor", result); return 1; }

    const ui32_t srcChannels = src.ChannelCount;
    const ui32_t dstChannels = (ui32_t)targetChannels;
    if (dstChannels > 64) {
        if (errOut && errCap > 0) snprintf(errOut, (size_t)errCap, "cannot widen to %u channels", dstChannels);
        return 1;
    }
    if (dstChannels < srcChannels) {
        if (errOut && errCap > 0)
            snprintf(errOut, (size_t)errCap,
                     "cannot narrow %u channels to %u", srcChannels, dstChannels);
        return 1;
    }
    // M5: sample width, channel count and rates bounded before any size is
    // derived from them — both the source frame and the widened one.
    ui32_t srcFrameSize = 0;
    if (!checked_pcm_frame_bytes(src, dstChannels, &srcFrameSize, errOut, errCap)) return 1;
    const ui32_t bytesPerSample = src.QuantizationBits / 8;

    // The labels describe the mix, so the SOURCE width decides whether an
    // optional request can be honoured — the widened container has no bed.
    mcaConfig = resolve_optional_mca(mcaConfig, srcChannels, &reader.OP1aHeader());

    PCM::AudioDescriptor dst = src;
    dst.ChannelCount = dstChannels;
    dst.BlockAlign = bytesPerSample * dstChannels;
    dst.AvgBps = (ui32_t)(dst.AudioSamplingRate.Quotient() * dst.BlockAlign);
    // Widening happens on the way to Bv2.1, where Configuration 4 plus labels
    // is the required answer. Without labels, keep the source's assignment
    // rather than blanking it — but never keep Configuration 4, which claims
    // labels that are no longer there. `channel_format_for_count` reads the
    // SOURCE width: the 16-slot container describes a 5.1 or 7.1 mix, and the
    // container width is not a configuration.
    if (mcaConfig && *mcaConfig) {
        dst.ChannelFormat = PCM::CF_CFG_4;
    } else if (src.ChannelFormat != PCM::CF_NONE
               && src.ChannelFormat != PCM::CF_CFG_4
               && src.ChannelFormat != PCM::CF_CFG_6) {
        dst.ChannelFormat = src.ChannelFormat;
    } else {
        dst.ChannelFormat = channel_format_for_count(srcChannels);
    }
    interop_channel_format(dst, useInterOpLabels, 0);

    WriterInfo info;
    default_writer_info(info);
    if (useInterOpLabels) info.LabelSetType = LS_MXF_INTEROP;
    if (newAssetUUID && *newAssetUUID && !decode_uuid(newAssetUUID, info.AssetUUID)) {
        if (errOut && errCap > 0) snprintf(errOut, (size_t)errCap, "bad asset UUID");
        return 1;
    }
    AESEncContext *enc = nullptr; HMACContext *hmac = nullptr;
    if (!setup_crypto(crypto, info, &enc, &hmac, errOut, errCap)) return 1;

    // Same as the plain rewrap: an encrypted source has to be decrypted on the
    // way in, or the reader hands back ciphertext that does not fit.
    AESDecContext *dec = nullptr; HMACContext *readHMAC = nullptr;
    if (!setup_decrypt(reader, sourceKeyHex, &dec, &readHMAC, errOut, errCap)) {
        delete enc; delete hmac; return 1;
    }

    PCM::MXFWriter writer;
    result = writer.OpenWrite(outPath, info, dst);
    if (ASDCP_FAILURE(result)) {
        delete enc; delete hmac; delete dec; delete readHMAC;
        fill_error(errOut, errCap, "OpenWrite", result); return 1;
    }

    // The labels describe the MIX, not the container: easyDCP's conformant
    // file has 16 channels and 7 labels. Deriving "auto" from the widened
    // count would ask for a 16-channel bed that does not exist.
    if (mcaConfig && *mcaConfig
        && !attach_mca_labels(writer.OP1aHeader(), mcaConfig, srcChannels,
                              mcaXmlOut, mcaXmlCap, errOut, errCap,
                              &reader.OP1aHeader())) {
        delete enc; delete hmac; delete dec; delete readHMAC; return 1;
    }

    ui32_t dstFrameSize = 0;
    if (!checked_pcm_frame_bytes(dst, dstChannels, &dstFrameSize, errOut, errCap)) {
        delete enc; delete hmac; delete dec; delete readHMAC; return 1;
    }
    PCM::FrameBuffer in(srcFrameSize + 128);
    PCM::FrameBuffer out(dstFrameSize);

    const ui32_t srcBlock = bytesPerSample * srcChannels;
    const ui32_t dstBlock = bytesPerSample * dstChannels;
    const ui32_t total = src.ContainerDuration;

    for (ui32_t i = 0; i < total; ++i) {
        result = reader.ReadFrame(i, in, dec, readHMAC);
        if (ASDCP_FAILURE(result)) {
            delete enc; delete hmac; delete dec; delete readHMAC;
            fill_error(errOut, errCap, "ReadFrame", result); return 1;
        }

        // M5: the frame on disk must be what the descriptor says. A file
        // declaring 24 fps over 23.976 frames (6006 bytes where 6000 were
        // promised) wrote 96 bytes past the widened buffer.
        if (in.Size() > srcFrameSize || in.Size() % srcBlock != 0
            || (unsigned long long)(in.Size() / srcBlock) * dstBlock > out.Capacity()) {
            delete enc; delete hmac; delete dec; delete readHMAC;
            if (errOut && errCap > 0)
                snprintf(errOut, (size_t)errCap,
                         "frame %u is %u bytes, which its descriptor (%u bytes per frame) does not allow",
                         i, in.Size(), srcFrameSize);
            return 1;
        }

        // Interleave: every sample block keeps its channels in slots 1..n and
        // the widened tail stays zero — RDD 52's unused slots "shall be silent".
        memset(out.Data(), 0, dstFrameSize);
        const ui32_t blocks = in.Size() / srcBlock;
        const byte_t *sp = in.RoData();
        byte_t *dp = out.Data();
        for (ui32_t b = 0; b < blocks; ++b) {
            memcpy(dp + (size_t)b * dstBlock, sp + (size_t)b * srcBlock, srcBlock);
        }
        out.Size(blocks * dstBlock);

        result = writer.WriteFrame(out, enc, hmac);
        if (ASDCP_FAILURE(result)) {
            delete enc; delete hmac; delete dec; delete readHMAC;
            fill_error(errOut, errCap, "WriteFrame", result); return 1;
        }

        if (progress && progress(progressCtx, i + 1, total)) {
            delete enc; delete hmac; delete dec; delete readHMAC;
            if (errOut && errCap > 0) snprintf(errOut, (size_t)errCap, "cancelled");
            return 2;
        }
    }

    result = writer.Finalize();
    delete enc; delete hmac; delete dec; delete readHMAC;
    if (ASDCP_FAILURE(result)) { fill_error(errOut, errCap, "Finalize", result); return 1; }
    return 0;
    });
}

int asdcpb_rewrap_mxf(const char *inPath,
                      const char *outPath,
                      const char *newAssetUUID,
                      int useInterOpLabels,
                      const ASDCPBCrypto *crypto,
                      const char *sourceKeyHex,
                      const char *mcaConfig,
                      int channelConfig,
                      char *mcaXmlOut, int mcaXmlCap,
                      ASDCPBProgress progress, void *progressCtx,
                      char *errOut, int errCap)
{
    return guarded(errOut, errCap, 1, [&]() -> int {
    if (!inPath || !outPath) return 1;
    byte_t uuid[Kumu::UUID_Length];
    if (!decode_uuid(newAssetUUID, uuid)) {
        if (errOut && errCap > 0) snprintf(errOut, (size_t)errCap, "bad asset UUID");
        return 1;
    }

    EssenceType_t type = ESS_UNKNOWN;
    Kumu::FileReaderFactory factory;
    Kumu::Result_t result = ASDCP::EssenceType(inPath, type, factory);
    if (ASDCP_FAILURE(result)) { fill_error(errOut, errCap, "EssenceType", result); return 1; }

    switch (type) {
    // Immersive audio rides ALONGSIDE the PCM bed as its own auxiliary track
    // file. It could not be rewrapped at all until now, which meant a package
    // carrying Atmos could not be re-UUIDed or turned into a version file
    // without losing its immersive track — the one asset nobody can
    // regenerate.
    //
    // `AtmosDescriptor` round-trips whole: FillAtmosDescriptor reads
    // FirstFrame, MaxChannelCount, MaxObjectCount, AtmosID and AtmosVersion
    // out of the source header and OpenWrite takes them back. That matters
    // more here than anywhere else in this file — the CPL mirrors those
    // numbers, and a rewrap that rebuilt the descriptor from defaults would
    // produce a track file quietly disagreeing with the composition that
    // references it. It is the same defect as the dropped colour ULs, and
    // this is the third essence type to meet it.
    case ESS_DCDATA_DOLBY_ATMOS:
        // An Atmos frame is a few kilobytes; 4 MB is headroom, not a guess at
        // a real size.
        return rewrap_essence<ATMOS::MXFReader, ATMOS::MXFWriter,
                              ATMOS::AtmosDescriptor, DCData::FrameBuffer>(
            inPath, outPath, uuid, useInterOpLabels, crypto, sourceKeyHex,
            nullptr, 0, nullptr, 0,
            0, 4 * 1024 * 1024,
            progress, progressCtx, errOut, errCap,
            &ATMOS::MXFReader::FillAtmosDescriptor);
    case ESS_DCDATA_UNKNOWN:
        // Auxiliary data of a kind we do not recognise. Carrying it across
        // unchanged is still the right answer — a package is not ours to
        // silently drop things from.
        return rewrap_essence<DCData::MXFReader, DCData::MXFWriter,
                              DCData::DCDataDescriptor, DCData::FrameBuffer>(
            inPath, outPath, uuid, useInterOpLabels, crypto, sourceKeyHex,
            nullptr, 0, nullptr, 0,
            0, 4 * 1024 * 1024,
            progress, progressCtx, errOut, errCap,
            &DCData::MXFReader::FillDCDataDescriptor);
    case ESS_JPEG_2000:
        // JPEG2000 codestreams: DCI 2K/4K frames stay under ~2.5 MB at the
        // 250 Mb/s ceiling; 16 MB leaves margin for HFR/oversized frames.
        return rewrap_essence<JP2K::MXFReader, JP2K::MXFWriter,
                              JP2K::PictureDescriptor, JP2K::FrameBuffer>(
            inPath, outPath, uuid, useInterOpLabels, crypto, sourceKeyHex,
            nullptr, 0, nullptr, 0,
            0, 16 * 1024 * 1024,
            progress, progressCtx, errOut, errCap,
            &JP2K::MXFReader::FillPictureDescriptor);
    case ESS_PCM_24b_48k:
    case ESS_PCM_24b_96k: {
        // Need the descriptor first to size the frame buffer.
        PCM::MXFReader probe(factory);
        result = probe.OpenRead(inPath);
        if (ASDCP_FAILURE(result)) { fill_error(errOut, errCap, "OpenRead", result); return 1; }
        PCM::AudioDescriptor descriptor;
        result = probe.FillAudioDescriptor(descriptor);
        if (ASDCP_FAILURE(result)) { fill_error(errOut, errCap, "FillAudioDescriptor", result); return 1; }
        const ui32_t frameSize = PCM::CalcFrameBufferSize(descriptor);
        probe.Close();
        return rewrap_essence<PCM::MXFReader, PCM::MXFWriter,
                              PCM::AudioDescriptor, PCM::FrameBuffer>(
            inPath, outPath, uuid, useInterOpLabels, crypto, sourceKeyHex,
            mcaConfig, channelConfig,
            mcaXmlOut, mcaXmlCap, descriptor.ChannelCount, frameSize,
            progress, progressCtx, errOut, errCap,
            &PCM::MXFReader::FillAudioDescriptor);
    }
    default:
        if (errOut && errCap > 0)
            snprintf(errOut, (size_t)errCap, "unsupported essence type %d for rewrap", (int)type);
        return 1;
    }
    });
}

// MARK: - Reading a sound track file back out as WAVs
//
// A sound MXF from an existing DCP is a routing source like any WAV — the
// import sheet has offered it since the routing was written — but the routed
// writer reads WAVs only, and handed the MXF it failed with "not a readable
// RIFF/WAVE file" at export. Unwrapping it to mono WAVs first keeps the writer
// exactly as it is: one parser, one copy loop.

static void put_le16(unsigned char *p, unsigned int v) { p[0] = v & 0xff; p[1] = (v >> 8) & 0xff; }
static void put_le32(unsigned char *p, unsigned long v) {
    p[0] = v & 0xff; p[1] = (v >> 8) & 0xff; p[2] = (v >> 16) & 0xff; p[3] = (v >> 24) & 0xff;
}

/// The 44-byte canonical header of a mono integer-PCM WAV holding
/// `dataBytes` of samples.
static void mono_wav_header(unsigned char h[44], unsigned int rate, unsigned int bits,
                            unsigned long dataBytes)
{
    const unsigned int block = bits / 8;
    // An odd data chunk is followed by a pad byte, which RIFF counts.
    memcpy(h, "RIFF", 4);  put_le32(h + 4, 36 + dataBytes + (dataBytes & 1));
    memcpy(h + 8, "WAVEfmt ", 8);
    put_le32(h + 16, 16); put_le16(h + 20, 1); put_le16(h + 22, 1);
    put_le32(h + 24, rate); put_le32(h + 28, rate * block);
    put_le16(h + 32, block); put_le16(h + 34, bits);
    memcpy(h + 36, "data", 4); put_le32(h + 40, dataBytes);
}

int asdcpb_unwrap_pcm_channels(const char *inPath,
                               const char *const *outPaths, int outCount,
                               const char *sourceKeyHex,
                               ASDCPBProgress progress, void *progressCtx,
                               char *errOut, int errCap)
{
    return guarded(errOut, errCap, 1, [&]() -> int {
    if (!inPath || !outPaths || outCount < 1) return 1;

    Kumu::FileReaderFactory factory;
    PCM::MXFReader reader(factory);
    Kumu::Result_t result = reader.OpenRead(inPath);
    if (ASDCP_FAILURE(result)) { fill_error(errOut, errCap, "OpenRead", result); return 1; }

    PCM::AudioDescriptor d;
    result = reader.FillAudioDescriptor(d);
    if (ASDCP_FAILURE(result)) { fill_error(errOut, errCap, "FillAudioDescriptor", result); return 1; }

    ui32_t frameSize = 0;
    if (!checked_pcm_frame_bytes(d, 64, &frameSize, errOut, errCap)) return 1;
    if ((int)d.ChannelCount != outCount) {
        if (errOut && errCap > 0)
            snprintf(errOut, (size_t)errCap, "the file has %u channel(s), %d output(s) given",
                     d.ChannelCount, outCount);
        return 1;
    }
    const ui32_t rate = (ui32_t)d.AudioSamplingRate.Quotient();
    const ui32_t bytes = d.QuantizationBits / 8;
    const ui32_t block = bytes * d.ChannelCount;

    AESDecContext *dec = nullptr; HMACContext *hmac = nullptr;
    if (!setup_decrypt(reader, sourceKeyHex, &dec, &hmac, errOut, errCap)) return 1;

    std::vector<FILE *> files((size_t)outCount, nullptr);
    auto closeAll = [&]() {
        for (auto *f : files) if (f) fclose(f);
        files.assign(files.size(), nullptr);
        delete dec; delete hmac; dec = nullptr; hmac = nullptr;
    };
    unsigned char header[44];
    mono_wav_header(header, rate, d.QuantizationBits, 0);   // sizes filled at the end
    for (int c = 0; c < outCount; ++c) {
        files[c] = outPaths[c] ? fopen(outPaths[c], "wb") : nullptr;
        if (!files[c] || fwrite(header, 1, 44, files[c]) != 44) {
            if (errOut && errCap > 0)
                snprintf(errOut, (size_t)errCap, "cannot write channel %d's WAV", c + 1);
            closeAll();
            return 1;
        }
    }

    PCM::FrameBuffer frame(frameSize + 128);
    std::vector<unsigned char> mono(frameSize / block * bytes + bytes);
    unsigned long long dataBytes = 0;
    const ui32_t total = d.ContainerDuration;
    for (ui32_t f = 0; f < total; ++f) {
        result = reader.ReadFrame(f, frame, dec, hmac);
        if (ASDCP_FAILURE(result)) {
            closeAll();
            fill_error(errOut, errCap, "ReadFrame", result);
            return 1;
        }
        if (frame.Size() > frameSize || frame.Size() % block != 0) {
            closeAll();
            if (errOut && errCap > 0)
                snprintf(errOut, (size_t)errCap, "edit unit %u does not match its descriptor", f);
            return 1;
        }
        const ui32_t samples = frame.Size() / block;
        const unsigned char *in = frame.RoData();
        for (int c = 0; c < outCount; ++c) {
            const unsigned char *src = in + c * bytes;
            unsigned char *dst = mono.data();
            for (ui32_t i = 0; i < samples; ++i) {
                memcpy(dst, src, bytes);
                dst += bytes; src += block;
            }
            if (fwrite(mono.data(), 1, (size_t)samples * bytes, files[c]) != (size_t)samples * bytes) {
                closeAll();
                if (errOut && errCap > 0)
                    snprintf(errOut, (size_t)errCap, "cannot write channel %d's WAV", c + 1);
                return 1;
            }
        }
        dataBytes += (unsigned long long)samples * bytes;
        if (dataBytes > 0xFFFFFFFFull - 36) {
            closeAll();
            if (errOut && errCap > 0)
                snprintf(errOut, (size_t)errCap, "a channel is too long for a WAV");
            return 1;
        }
        if (progress && progress(progressCtx, f + 1, total)) {
            closeAll();
            if (errOut && errCap > 0) snprintf(errOut, (size_t)errCap, "cancelled");
            return 2;
        }
    }

    mono_wav_header(header, rate, d.QuantizationBits, (unsigned long)dataBytes);
    const unsigned char pad = 0;
    for (int c = 0; c < outCount; ++c) {
        if (((dataBytes & 1) && fwrite(&pad, 1, 1, files[c]) != 1)
            || fseeko(files[c], 0, SEEK_SET) != 0 || fwrite(header, 1, 44, files[c]) != 44
            || fclose(files[c]) != 0) {
            files[c] = nullptr;
            closeAll();
            if (errOut && errCap > 0)
                snprintf(errOut, (size_t)errCap, "cannot finish channel %d's WAV", c + 1);
            return 1;
        }
        files[c] = nullptr;
    }
    closeAll();
    return 0;
    });
}

// MARK: - Authoring a picture track file from JPEG2000 codestreams
//
// The mirror of the rewrap path: rewrap moves essence that is already wrapped,
// this wraps essence that has never been in an MXF. `JP2K::SequenceParser`
// does the reading — it takes the ordered file list, validates that every
// codestream agrees with the first (asdcplib calls this "pedantic" mode) and
// hands back one frame at a time.
//
// Colour is the part the codestream cannot carry. A JPEG2000 codestream says
// how many components there are and how deep they are, and says nothing about
// what they mean; a DCDM's X'Y'Z' and a Rec. 709 mezzanine are the same twelve
// bits three times over. The labels live in the RGBAEssenceDescriptor, and if
// nobody writes them the file claims nothing — the same defect
// `copy_picture_color_metadata` fixes on the rewrap side, arriving here by a
// different road.

static void set_picture_color_metadata(MXF::OP1aHeader &header, int colorSpace, ui32_t depth)
{
    if (colorSpace == ASDCPBPictureColorNone) return;

    const Dictionary *dict = &DefaultSMPTEDict();
    MXF::InterchangeObject *obj = nullptr;
    if (ASDCP_FAILURE(header.GetMDObjectByType(dict->ul(MDD_RGBAEssenceDescriptor), &obj)))
        return;
    MXF::RGBAEssenceDescriptor *d = dynamic_cast<MXF::RGBAEssenceDescriptor *>(obj);
    if (!d) return;

    switch (colorSpace) {
    case ASDCPBPictureColorRec709:
        d->ColorPrimaries.set(dict->ul(MDD_ColorPrimaries_ITU709));
        d->TransferCharacteristic.set(dict->ul(MDD_TransferCharacteristic_ITU709));
        d->CodingEquations.set(dict->ul(MDD_CodingEquations_709));
        break;
    case ASDCPBPictureColorP3D65:
        d->ColorPrimaries.set(dict->ul(MDD_ColorPrimaries_P3D65));
        d->TransferCharacteristic.set(dict->ul(MDD_TransferCharacteristic_Gamma_2_6));
        break;
    case ASDCPBPictureColorRec2020:
        d->ColorPrimaries.set(dict->ul(MDD_ColorPrimaries_ITU2020));
        d->TransferCharacteristic.set(dict->ul(MDD_TransferCharacteristic_ITU2020));
        d->CodingEquations.set(dict->ul(MDD_CodingEquations_Rec2020));
        break;
    case ASDCPBPictureColorDCDM:
    default:
        // ST 428-1: the DCDM colour encoding, gamma 2.6, full-range 12-bit
        // X'Y'Z'. There are no coding equations — the essence is already
        // three independent components, not a luma/chroma decomposition — so
        // CodingEquations is deliberately left unset rather than filled with
        // a matrix that does not apply.
        d->ColorPrimaries.set(dict->ul(MDD_ColorPrimaries_SMPTE_DCDM));
        d->TransferCharacteristic.set(dict->ul(MDD_TransferCharacteristic_ST428));
        break;
    }

    // Full range, at whatever depth the codestream actually carries — taken
    // from the SIZ marker by the caller rather than assumed to be twelve bits,
    // because a 16-bit mezzanine wrapped through here would otherwise be told
    // it tops out at 4095.
    if (!d->ComponentMaxRef.empty()) return;
    if (depth < 1 || depth > 16) depth = 12;
    d->ComponentMaxRef.set((1u << depth) - 1u);
    d->ComponentMinRef.set(0);
}

static bool read_frame_manifest(const char *manifestPath,
                                std::list<std::string> &out,
                                char *errOut, int errCap)
{
    FILE *f = fopen(manifestPath, "rb");
    if (!f) {
        if (errOut && errCap > 0)
            snprintf(errOut, (size_t)errCap, "cannot open frame manifest");
        return false;
    }
    std::string line;
    int c;
    while ((c = fgetc(f)) != EOF) {
        if (c == '\n' || c == '\r') {
            if (!line.empty()) { out.push_back(line); line.clear(); }
        } else {
            line.push_back((char)c);
        }
    }
    if (!line.empty()) out.push_back(line);
    fclose(f);
    if (out.empty()) {
        if (errOut && errCap > 0)
            snprintf(errOut, (size_t)errCap, "frame manifest is empty");
        return false;
    }
    return true;
}

int asdcpb_write_jp2k(const char *manifestPath,
                      const char *outPath,
                      ASDCPBPictureInfo info,
                      const ASDCPBCrypto *crypto,
                      ASDCPBProgress progress, void *progressCtx,
                      char *errOut, int errCap)
{
    return guarded(errOut, errCap, 1, [&]() -> int {
    if (!manifestPath || !outPath) return 1;
    if (info.editRateNum <= 0 || info.editRateDen <= 0) {
        if (errOut && errCap > 0) snprintf(errOut, (size_t)errCap, "bad edit rate");
        return 1;
    }
    byte_t uuid[Kumu::UUID_Length];
    if (!decode_uuid(info.assetUUID, uuid)) {
        if (errOut && errCap > 0) snprintf(errOut, (size_t)errCap, "bad asset UUID");
        return 1;
    }

    std::list<std::string> frames;
    if (!read_frame_manifest(manifestPath, frames, errOut, errCap)) return 1;
    const ui32_t total = (ui32_t)frames.size();

    JP2K::SequenceParser parser;
    // Pedantic: every codestream must agree with the first. A sequence that
    // changes geometry or coding style halfway through produces a track file
    // no server will play, and finding that out at the projector is worse
    // than finding it out here.
    Kumu::Result_t result = parser.OpenRead(frames, true);
    if (ASDCP_FAILURE(result)) { fill_error(errOut, errCap, "OpenRead", result); return 1; }

    JP2K::PictureDescriptor descriptor;
    result = parser.FillPictureDescriptor(descriptor);
    if (ASDCP_FAILURE(result)) { fill_error(errOut, errCap, "FillPictureDescriptor", result); return 1; }

    descriptor.EditRate = Rational(info.editRateNum, info.editRateDen);
    descriptor.SampleRate = descriptor.EditRate;
    descriptor.ContainerDuration = total;

    WriterInfo writerInfo;
    default_writer_info(writerInfo);
    memcpy(writerInfo.AssetUUID, uuid, Kumu::UUID_Length);
    if (info.useInterOpLabels) writerInfo.LabelSetType = LS_MXF_INTEROP;

    AESEncContext *enc = nullptr; HMACContext *hmac = nullptr;
    if (!setup_crypto(crypto, writerInfo, &enc, &hmac, errOut, errCap)) return 1;

    JP2K::MXFWriter writer;
    result = writer.OpenWrite(outPath, writerInfo, descriptor);
    if (ASDCP_FAILURE(result)) {
        delete enc; delete hmac;
        fill_error(errOut, errCap, "OpenWrite", result); return 1;
    }

    // Ssize is the ISO 15444-1 A.5.1 encoding: low seven bits are depth - 1,
    // the top bit is the sign.
    const ui32_t depth = (descriptor.Csize > 0)
        ? (ui32_t)((descriptor.ImageComponents[0].Ssize & 0x7f) + 1) : 12;
    set_picture_color_metadata(writer.OP1aHeader(), info.colorSpace, depth);

    // DCI caps a 2K/4K frame at 1302083 bytes; 16 MB is the same headroom the
    // rewrap path allows, and covers an oversized or non-conformant source.
    JP2K::FrameBuffer frame(16 * 1024 * 1024);
    for (ui32_t i = 0; i < total; ++i) {
        result = parser.ReadFrame(frame);
        if (ASDCP_FAILURE(result)) {
            delete enc; delete hmac;
            fill_error(errOut, errCap, "ReadFrame", result); return 1;
        }
        result = writer.WriteFrame(frame, enc, hmac);
        if (ASDCP_FAILURE(result)) {
            delete enc; delete hmac;
            fill_error(errOut, errCap, "WriteFrame", result); return 1;
        }
        if (progress && progress(progressCtx, i + 1, total)) {
            delete enc; delete hmac;
            if (errOut && errCap > 0) snprintf(errOut, (size_t)errCap, "cancelled");
            return 2;
        }
    }

    result = writer.Finalize();
    delete enc; delete hmac;
    if (ASDCP_FAILURE(result)) { fill_error(errOut, errCap, "Finalize", result); return 1; }
    return 0;
    });
}

// MARK: - Immersive audio
//
// AlphaDCP carries immersive audio; it does not render it. Turning an object
// bitstream into speaker feeds needs a licensed renderer, and a proxy render
// of our own would be a number nobody could sign off against. So everything
// here reads metadata: enough to identify the track, place it in a reel,
// check a CPL against it and carry it through a rewrap intact.

int asdcpb_essence_kind(const char *inPath, char *errOut, int errCap)
{
    return guarded(errOut, errCap, ASDCPBEssenceUnknown, [&]() -> int {
    if (!inPath) return ASDCPBEssenceUnknown;
    Kumu::FileReaderFactory factory;
    EssenceType_t type = ESS_UNKNOWN;
    Kumu::Result_t result = ASDCP::EssenceType(inPath, type, factory);
    if (ASDCP_FAILURE(result)) {
        fill_error(errOut, errCap, "EssenceType", result);
        return ASDCPBEssenceUnknown;
    }
    switch (type) {
    case ESS_JPEG_2000:
    case ESS_JPEG_2000_S:
    case ESS_MPEG2_VES:
    case ESS_AS02_JPEG_2000:
    case ESS_JPEG_XS:
    case ESS_AS02_JPEG_XS:
        return ASDCPBEssencePicture;
    case ESS_PCM_24b_48k:
    case ESS_PCM_24b_96k:
    case ESS_AS02_PCM_24b_48k:
    case ESS_AS02_PCM_24b_96k:
        return ASDCPBEssenceSound;
    case ESS_TIMED_TEXT:
    case ESS_AS02_TIMED_TEXT:
        return ASDCPBEssenceTimedText;
    case ESS_DCDATA_DOLBY_ATMOS:
        return ASDCPBEssenceDolbyAtmos;
    case ESS_AS02_IAB:
        return ASDCPBEssenceIAB;
    case ESS_DCDATA_UNKNOWN:
        return ASDCPBEssenceData;
    default:
        return ASDCPBEssenceUnknown;
    }
    });
}

int asdcpb_probe_atmos(const char *inPath,
                       ASDCPBAtmosInfo *infoOut,
                       char *errOut, int errCap)
{
    return guarded(errOut, errCap, 1, [&]() -> int {
    if (!inPath || !infoOut) return 1;
    memset(infoOut, 0, sizeof(*infoOut));
    infoOut->maxChannelCount = -1;
    infoOut->maxObjectCount = -1;
    infoOut->atmosVersion = -1;

    Kumu::FileReaderFactory factory;
    ATMOS::MXFReader reader(factory);
    Kumu::Result_t result = reader.OpenRead(inPath);
    if (ASDCP_FAILURE(result)) { fill_error(errOut, errCap, "OpenRead", result); return 1; }

    ATMOS::AtmosDescriptor descriptor;
    result = reader.FillAtmosDescriptor(descriptor);
    if (ASDCP_FAILURE(result)) { fill_error(errOut, errCap, "FillAtmosDescriptor", result); return 1; }

    WriterInfo info;
    if (ASDCP_SUCCESS(reader.FillWriterInfo(info))) {
        infoOut->isEncrypted = info.EncryptedEssence ? 1 : 0;
    }

    infoOut->editRateNum = descriptor.EditRate.Numerator;
    infoOut->editRateDen = descriptor.EditRate.Denominator;
    infoOut->containerDuration = descriptor.ContainerDuration;
    infoOut->maxChannelCount = (int)descriptor.MaxChannelCount;
    infoOut->maxObjectCount = (int)descriptor.MaxObjectCount;
    infoOut->firstFrame = (int)descriptor.FirstFrame;
    infoOut->atmosVersion = (int)descriptor.AtmosVersion;

    char idBuffer[64] = {0};
    Kumu::UUID atmosID(descriptor.AtmosID);
    atmosID.EncodeHex(idBuffer, (ui32_t)sizeof(idBuffer));
    snprintf(infoOut->atmosID, sizeof(infoOut->atmosID), "%s", idBuffer);
    return 0;
    });
}

int asdcpb_probe_iab(const char *inPath,
                     ASDCPBIABInfo *infoOut,
                     char *errOut, int errCap)
{
    return guarded(errOut, errCap, 1, [&]() -> int {
    if (!inPath || !infoOut) return 1;
    memset(infoOut, 0, sizeof(*infoOut));

    Kumu::FileReaderFactory factory;
    AS_02::IAB::MXFReader reader(factory);
    Kumu::Result_t result = reader.OpenRead(inPath);
    if (ASDCP_FAILURE(result)) { fill_error(errOut, errCap, "OpenRead", result); return 1; }

    ui32_t frames = 0;
    result = reader.GetFrameCount(frames);
    if (ASDCP_FAILURE(result)) { fill_error(errOut, errCap, "GetFrameCount", result); return 1; }
    infoOut->frameCount = frames;

    WriterInfo info;
    if (ASDCP_SUCCESS(reader.FillWriterInfo(info))) {
        infoOut->isEncrypted = info.EncryptedEssence ? 1 : 0;
    }

    // WriterInfo carries identity and encryption, not timing — the edit rate
    // lives in the essence descriptor, so it is read from the header rather
    // than guessed at 24.
    //
    // By the IAB descriptor's OWN type, not by FileDescriptor.
    // `GetMDObjectByType` matches the object's UL exactly and does not walk a
    // subclass chain, so asking for MDD_FileDescriptor on an
    // IABEssenceDescriptor finds nothing and returns a silent zero — which is
    // exactly what the first real IAB track file read back.
    const Dictionary *dict = &DefaultSMPTEDict();
    MXF::InterchangeObject *obj = nullptr;
    const MDD_t candidates[] = { MDD_IABEssenceDescriptor,
                                 MDD_WaveAudioDescriptor,
                                 MDD_GenericSoundEssenceDescriptor,
                                 MDD_FileDescriptor };
    for (MDD_t which : candidates) {
        if (ASDCP_FAILURE(reader.OP1aHeader().GetMDObjectByType(dict->ul(which), &obj))) continue;
        if (MXF::FileDescriptor *fd = dynamic_cast<MXF::FileDescriptor *>(obj)) {
            infoOut->editRateNum = fd->SampleRate.Numerator;
            infoOut->editRateDen = fd->SampleRate.Denominator;
            if (!fd->ContainerDuration.empty() && infoOut->frameCount == 0) {
                infoOut->frameCount = (unsigned int)fd->ContainerDuration.const_get();
            }
            break;
        }
    }
    return 0;
    });
}
