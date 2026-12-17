#ifndef ASDCPBridge_h
#define ASDCPBridge_h

// C bridge over asdcplib (BSD-3, CineCert) for the pieces AlphaSub needs:
// SMPTE 429-5 timed-text MXF writing and 429-3 PCM (silence) writing.
// Encryption contexts arrive with phase 5b.

#ifdef __cplusplus
extern "C" {
#endif

typedef struct {
    int editRateNum;
    int editRateDen;
    unsigned int containerDuration;      // edit units
    const char *assetUUID;               // "xxxxxxxx-xxxx-..." (lowercase ok)
    const char *namespaceName;           // 428-7 namespace of the XML
    const char *languageTag;             // RFC 5646, e.g. "fr"
    // ResourceID of the timed-text document in the descriptor. ST 429-5
    // wants it to equal the XML's <Id>; it must DIFFER from the MXF
    // track-file id (assetUUID) or ClairMeta warns about Dolby servers
    // prior to 2.8.18. NULL/empty = fall back to assetUUID (legacy).
    const char *resourceUUID;
} ASDCPBTimedTextInfo;

typedef struct {
    const char *uuid;                    // matches the XML's LoadFont URN
    const char *path;                    // resource file on disk
    int isPNG;                           // 0 = OpenType font, 1 = PNG
} ASDCPBAncillary;

// AES-128 essence encryption (SMPTE 429-6). NULL crypto pointer = plaintext.
typedef struct {
    const char *keyHex;        // 32 hex chars = 16-byte AES content key
    const char *keyIdUUID;     // CryptographicKeyID written into the MXF
    const char *contextIdUUID; // ContextID written into the MXF
} ASDCPBCrypto;

/// Writes a SMPTE 429-5 timed-text MXF: the 428-7 XML as the essence plus
/// each ancillary resource (fonts/PNGs). Returns 0 on success; on failure
/// returns nonzero and fills errOut with a readable reason.
int asdcpb_write_timed_text(const char *xmlUTF8,
                            ASDCPBTimedTextInfo info,
                            const ASDCPBAncillary *ancillaries,
                            int ancillaryCount,
                            const char *outPath,
                            const ASDCPBCrypto *crypto,
                            char *errOut, int errCap);

/// Writes a SMPTE 429-3 PCM MXF of digital silence: 48 kHz, 24-bit,
/// `channels` channels, `durationFrames` edit units at the given edit rate.
/// `mcaConfig` — an ST 377-4 MCA configuration string such as
/// "51(L,R,C,LFE,Ls,Rs),HI". When non-null and non-empty the file signals
/// ChannelAssignment = Configuration 4 (Wild Track Format) and carries the
/// matching MCA sub-descriptors, as RDD 52 §10.3 requires. Pass null to write
/// exactly what earlier versions wrote.
///
/// `channelConfig` — an explicit ST 429-2 Annex A configuration number
/// (1 = 5.1, 2 = 6.1, 3 = 7.1 SDDS, 4 = Wild Track, 5 = 7.1 DS, 6 = MCA), used
/// when `mcaConfig` is absent. 0 means "decide from the channel count".
///
/// A sound track file always ends up declaring one or the other: an
/// unlabelled file is not a legal DCP sound track and easyDCP rejects it with
/// "Audio Channel Format (Not Labeled) not supported by specification".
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
                             char *errOut, int errCap);

/// Reads the MXF track-file id (WriterInfo AssetUUID) — the identity the CPL /
/// ASSETMAP reference. Writes a lowercased hyphenated UUID into uuidOut.
int asdcpb_read_mxf_asset_uuid(const char *inPath,
                               char *uuidOut, int uuidCap,
                               char *errOut, int errCap);

/// Generates a random AES-128 content key. Writes 32 hex chars + NUL into
/// keyHexOut (needs >= 33 bytes). Returns 0 on success.
int asdcpb_random_key_hex(char *keyHexOut, int cap);

/// Reads the NamespaceName from a timed-text (429-5) MXF's descriptor and
/// writes it (NUL-terminated) into nsOut. Strict players match this against
/// the XML's own root namespace. Returns 0 on success.
int asdcpb_read_timed_text_namespace(const char *inPath,
                                     char *nsOut, int nsCap,
                                     char *errOut, int errCap);

/// Reads the main 428-7 XML back out of a 429-5 MXF via asdcplib's own reader
/// (the same path EasyDCP uses). Returns 0 on success.
int asdcpb_read_timed_text(const char *inPath,
                           char *xmlOut, int xmlCap,
                           char *errOut, int errCap);

/// Writes each ancillary resource (font, PNG) of a plaintext 429-5 MXF named
/// in `uuidsCSV` (comma-separated UUIDs) to `<outDir>/<32 lowercase hex>`,
/// read by AncillaryResourceID through asdcplib's own reader. Returns 0 when
/// every ID was found.
int asdcpb_extract_timed_text_resources(const char *inPath,
                                        const char *uuidsCSV,
                                        const char *outDir,
                                        char *errOut, int errCap);

/// Per-frame progress during rewrap. Return nonzero to cancel.
typedef int (*ASDCPBProgress)(void *ctx, unsigned int frame, unsigned int total);

/// Rewraps a JPEG2000 or PCM MXF track file into a fresh container with the
/// caller-supplied asset UUID — byte-identical essence, new file/metadata
/// UUIDs. Returns 0 on success, 2 on cancellation, 1 on failure.
/// `mcaConfig` and `channelConfig` apply to PCM essence only and have the same
/// meaning as in `asdcpb_write_pcm_silence`; both are ignored for picture.
///
/// With neither set, the SOURCE's channel assignment is carried across. It
/// used to be erased: a Resolve DCP declaring Configuration 4 was rewrapped
/// into one declaring nothing, and every composition referencing it failed
/// validation.
/// `sourceKeyHex` — the 32-hex-digit AES-128 content key of the SOURCE file,
/// when that file is itself encrypted (429-6). Required in that case: reading
/// an encrypted track file without a decryption context yields the ciphertext
/// triplet, which does not fit a frame buffer sized for the plaintext, and the
/// rewrap failed with "ReadFrame: The given buffer is too small" — a message
/// that describes the symptom and hides the cause. Pass null for a plaintext
/// source. Decrypting on read is independent of `crypto`, which encrypts on
/// write: a package can be re-keyed by supplying both.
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
                      char *errOut, int errCap);

/// One channel of a routed sound MXF's container, in container order: the
/// first entry is channel 1 of the file, whatever the layout calls it.
///
/// The caller decides the order — RDD 52 Table 3's fixed 16 slots for a Bv2.1
/// package, ST 429-2 Annex A's straight-through numbering otherwise. The
/// bridge writes what it is handed and does not know either map.
typedef struct {
    /// Source WAV. NULL or empty writes digital silence in this slot, which
    /// is what RDD 52 §10.3.1 requires of a slot the mix does not use.
    const char *wavPath;
    /// 1-based channel within that WAV. An interleaved 5.1 file feeds six
    /// container slots by appearing six times with 1…6 here.
    int channelInFile;
} ASDCPBRoutedChannel;

/// Writes a SMPTE 429-3 PCM MXF from routed WAV sources — the essence path
/// the audio routing has always described and no writer could produce.
///
/// 48 kHz / 24-bit, `channelCount` container channels interleaved in the given
/// order. 24-bit sources are copied through byte for byte; 16-bit sources are
/// shifted into the 24-bit container (`<< 8`, bit-exact, not a conversion).
/// Anything else — float, 32-bit, another sample rate — is rejected by name
/// rather than converted here: resampling belongs to ffmpeg, upstream, so this
/// stays an exact writer.
///
/// `sourceOffsetFrames` skips that many edit units into every source before
/// the first sample is read. A composition's reels are consecutive spans of
/// one continuous mix, so reel *n* starts where reels 1…n−1 ended.
///
/// A source too short for `sourceOffsetFrames + durationFrames` is an error.
/// Padding it with silence would ship a package whose sound stops before the
/// picture does, and nothing downstream would report it.
///
/// `mcaConfig`, `channelConfig`, `mcaXmlOut` and the crypto struct behave
/// exactly as in `asdcpb_write_pcm_silence`.
///
/// Returns 0 on success, 2 on cancellation, 1 on failure.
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
                            char *errOut, int errCap);

/// Reads a WAV's format through the same parser `asdcpb_write_pcm_routed`
/// uses, so "will this be accepted?" is answered by the code that will do the
/// accepting rather than by a second implementation that can drift from it.
///
/// `formatTagOut` is the EFFECTIVE format code: WAVE_FORMAT_EXTENSIBLE
/// (0xFFFE) is resolved through its SubFormat GUID, so a float file declared
/// as extensible reports 3 rather than passing for integer PCM.
///
/// Returns 0 when the file parses (whether or not a DCP could carry it) and
/// 1 when it is not a readable WAV, filling errOut either way on failure.
int asdcpb_probe_wav(const char *inPath,
                     int *channelsOut, int *bitsOut, int *sampleRateOut,
                     int *formatTagOut, long long *framesOut,
                     char *errOut, int errCap);

/// Reads one edit unit of PCM essence into `out`, interleaved exactly as the
/// file carries it, and reports the byte count in `bytesOut`.
///
/// Plaintext essence only — an encrypted file needs its content key, which
/// belongs to the KDM path. Exists so the routed writer can be verified
/// through the samples it actually wrote: the channel ORDER is the whole
/// point of routing, and a descriptor says nothing about it.
int asdcpb_read_pcm_frame(const char *inPath,
                          unsigned int frameIndex,
                          unsigned char *out, int outCap, int *bytesOut,
                          char *errOut, int errCap);

/// Reads a PCM sound MXF's layout: channel count, bit depth, sample rate and
/// duration in samples. Returns 0 on success.
///
/// Nothing in the read path reported a channel count, so an imported sound MXF
/// could only ever be routed one channel at a time — the operator had to know
/// what was in the file and say so six times.
int asdcpb_probe_pcm(const char *inPath,
                     int *channelsOut, int *bitsOut, int *sampleRateOut,
                     long long *samplesOut,
                     char *errOut, int errCap);

/// Reads an existing PCM sound MXF's MCA sub-descriptors and returns the
/// RDD 52 §8.6.4 Reg-XML the CPL must mirror them with.
///
/// A VF references its OV's sound track file and a `copy` OV ships it
/// bit-exact; neither rewrites it, so neither had any MCA XML to put in the
/// CPL — and easyDCP fails the composition with "MCA Sub Descriptors missing
/// for CPL". The labels are in the file; this reads them back out.
///
/// Returns 0 on success, 2 when the file carries no MCA labels at all (not an
/// error — an unlabelled source has nothing to mirror), 1 on failure.
int asdcpb_read_mca_labels(const char *inPath,
                           char *xmlOut, int xmlCap,
                           char *errOut, int errCap);

/// Serialises a pair of MCA sub-descriptors with EVERY ST 377-4 property set,
/// each to a value naming itself ("MCATitle", "MCAAudioElementKind", …).
///
/// Exists for the test suite. asdcplib's config parser sets only four of the
/// properties, so a sound MXF this app can author cannot distinguish a
/// field-complete §8.6.4 mirror from one that quietly drops MCATitle — and that
/// omission shipped, failing every rewrapped package whose source named its
/// audio. Verifying the serialiser needs a descriptor carrying all of them,
/// which only this can build.
int asdcpb_mca_mirror_of_populated_descriptors(char *xmlOut, int xmlCap,
                                              char *errOut, int errCap);

/// Rewraps a PCM sound MXF into a WIDER channel container, the source
/// channels in slots 1..n and the rest digital silence.
///
/// RDD 52 §10.3.1 Table 3 is a fixed 16-slot map, not a free pool: a
/// conformant Bv2.1 sound track file has 16 channels whatever the mix uses,
/// with the unused slots silent. A 5.1 file relabelled in place stays
/// non-conformant because the CONTAINER is the wrong width — which is why a
/// 6-channel MXF fails "Multi Channel Audio Labeling/Layout not conform to
/// RDD-52" no matter how it is labelled.
///
/// `mcaConfig` and `mcaXmlOut` behave as in `asdcpb_write_pcm_silence`.
/// Returns 0 on success, 2 on cancellation, 1 on failure.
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
                              char *errOut, int errCap);

/// Unwraps a PCM sound MXF into one mono WAV per channel, in channel order:
/// `outPaths[i]` receives channel i + 1, at the file's own sample rate and
/// sample width. `outCount` must equal the file's channel count.
///
/// One file per channel, not the mix as it is: a WAV's size fields are 32-bit,
/// and a 16-channel reel of an hour does not fit in one. A mono 24-bit WAV
/// holds over eight hours. This is what lets a sound track file from an
/// existing DCP be a routing source: the routed writer reads WAVs only.
///
/// `sourceKeyHex` (32 hex digits) decrypts an encrypted file; NULL for a
/// plaintext one, and an encrypted file without it fails by name.
/// Returns 0 on success, 2 on cancellation, 1 on failure.
int asdcpb_unwrap_pcm_channels(const char *inPath,
                               const char *const *outPaths, int outCount,
                               const char *sourceKeyHex,
                               ASDCPBProgress progress, void *progressCtx,
                               char *errOut, int errCap);

/// Generates a SMPTE 430-2 signer certificate chain (root, intermediate,
/// leaf) as PEM files root.pem/.key, intermediate.pem/.key, leaf.pem/.key
/// in outDir. Returns 0 on success.
int asdcpb_generate_signer_chain(const char *outDir, const char *organization,
                                 char *errOut, int errCap);

/// Signs a CPL/PKL XML in place with an enveloped XML digital signature
/// (exclusive c14n, RSA-SHA256), appending Signer + ds:Signature. Reads the
/// leaf key + the three chain certs (intermediate/root may be NULL).
int asdcpb_sign_xml(const char *xmlPath, const char *leafKeyPath,
                    const char *leafCertPath, const char *interCertPath,
                    const char *rootCertPath, const char *outPath,
                    char *errOut, int errCap);

/// As asdcpb_sign_xml, choosing the SignatureMethod: RSA-SHA1 when `rsaSHA1`
/// is non-zero (InterOp packages), RSA-SHA256 otherwise (SMPTE).
int asdcpb_sign_xml_ex(const char *xmlPath, const char *leafKeyPath,
                       const char *leafCertPath, const char *interCertPath,
                       const char *rootCertPath, const char *outPath,
                       int rsaSHA1, char *errOut, int errCap);

/// One content key destined for a KDM.
typedef struct {
    const char *keyType;    // "MDIK" / "MDAK" / "MDSK" (or MDEK, FMIK, FMAK); NULL = MDIK
    const char *keyIdUUID;  // urn:uuid or bare UUID of the key, nothing after it
    const char *keyHex;     // exactly 32 hex chars — the AES-128 content key
} ASDCPBKDMKey;

/// Generates a SMPTE 430-1 KDM (wrapped in a 430-3 ETM) that delivers the
/// given content keys to a recipient (projector/SMS) certificate. Each key is
/// packed into the 138-byte 430-1 cipher block and RSA-OAEP-wrapped to the
/// recipient public key; the ETM is signed (two references over
/// AuthenticatedPublic + AuthenticatedPrivate) with our signer chain.
///
/// `notValidBefore`/`notValidAfter` must be 25-char ISO 8601 with a numeric
/// zone (e.g. "2026-01-01T00:00:00+00:00"). Writes the KDM XML to outPath.
/// Returns 0 on success.
int asdcpb_generate_kdm(const char *recipientCertPath,
                        const char *signerLeafKeyPath,
                        const char *signerLeafCertPath,
                        const char *signerInterCertPath,
                        const char *signerRootCertPath,
                        const char *cplId,
                        const char *contentTitle,
                        const char *annotationText,
                        const char *notValidBefore,
                        const char *notValidAfter,
                        const ASDCPBKDMKey *keys, int keyCount,
                        const char *outPath,
                        char *errOut, int errCap);

/// RSA-OAEP decrypts one base64-encoded KDM cipher block with an unencrypted
/// PEM private key (SMPTE 430-1: OAEP with SHA-1, the OpenSSL EVP default —
/// the mirror of the wrap in asdcpb_generate_kdm). Writes the plaintext (the
/// 138-byte 430-1 cipher block) into plainOut and its length into
/// plainLenOut. Returns 0 on success.
int asdcpb_rsa_oaep_decrypt(const char *privKeyPath,
                            const char *cipherB64,
                            unsigned char *plainOut, int plainCap,
                            int *plainLenOut,
                            char *errOut, int errCap);

/// What `asdcpb_verify_etm_signature` found. Thumbprints are ST 430-2:
/// base64(SHA-1(TBSCertificate)). `signerCertificateDigest` is
/// base64(SHA-1(whole DER)), the form this package wrote into KDM cipher
/// blocks before it used the standard one. The two octet buffers are the exact
/// bytes each reference digest covered (canonical XML, no comments), malloc'd;
/// release them with `asdcpb_etm_verification_release`.
typedef struct {
    char signerSubject[1024];
    char signerThumbprint[64];
    char signerCertificateDigest[64];
    char rootSubject[1024];
    char rootThumbprint[64];
    char *authenticatedPublic;
    int authenticatedPublicLength;
    char *authenticatedPrivate;
    int authenticatedPrivateLength;
} ASDCPBETMVerification;

/// Verifies the XML signature of an ST 430-3 ETM (a KDM): the document's shape
/// (exactly one AuthenticatedPublic, AuthenticatedPrivate and ds:Signature
/// under the root), both reference digests, the RSA signature over SignedInfo
/// with the KeyInfo certificate the Signer element names, and that the KeyInfo
/// certificates chain from that signer to a self-signed root they include,
/// each valid at `checkTime` (Unix seconds; 0 skips the dates). It does NOT
/// decide whether that root is trusted: its subject and thumbprint are
/// returned for the caller to show. Read the KDM's content ONLY from the
/// returned octets. Returns 0 when everything holds; otherwise 1 with the
/// reason in errOut and nothing to release.
int asdcpb_verify_etm_signature(const char *xml, int xmlLen,
                                long long checkTime,
                                ASDCPBETMVerification *result,
                                char *errOut, int errCap);

/// Frees the octet buffers of a successful verification.
void asdcpb_etm_verification_release(ASDCPBETMVerification *result);

/// The ST 430-2 thumbprint (base64(SHA-1(TBSCertificate))) and the whole-DER
/// digest (base64(SHA-1(DER))) of one DER certificate. Returns 0 on success.
int asdcpb_certificate_thumbprints(const unsigned char *der, int derLen,
                                   char *tbsOut, int tbsCap,
                                   char *wholeOut, int wholeCap);


// MARK: - Authoring a picture track file

/// Colour signalling written into the picture descriptor of a freshly authored
/// JPEG2000 track file.
///
/// A DCI package is X'Y'Z' and nothing else — `ASDCPBPictureColorDCDM` is the
/// only value a distribution DCP may carry. The display-referred labels exist
/// for mezzanine and IMF-adjacent work, where the essence really is Rec. 709
/// or P3, and for round-tripping a source whose primaries we were told.
typedef enum {
    ASDCPBPictureColorDCDM    = 0,  ///< ST 428-1 X'Y'Z', gamma 2.6
    ASDCPBPictureColorRec709  = 1,
    ASDCPBPictureColorP3D65   = 2,
    ASDCPBPictureColorRec2020 = 3,
    ASDCPBPictureColorNone    = 4,  ///< write no colour labels at all
} ASDCPBPictureColor;

typedef struct {
    int editRateNum;                 // 24, 25, 48000 …
    int editRateDen;                 // 1, 1, 1001 …
    const char *assetUUID;           // track-file id
    int useInterOpLabels;            // 1 = MXF Interop, 0 = SMPTE
    int colorSpace;                  // ASDCPBPictureColor
} ASDCPBPictureInfo;

/// Wraps a sequence of JPEG2000 codestreams into a SMPTE 429-4 picture track
/// file. `manifestPath` names a UTF-8 text file with one codestream path per
/// line, in presentation order — the frame list of a feature is six figures
/// long, which is an argv this bridge should not have to carry.
///
/// The descriptor comes from the FIRST codestream, so every frame in the list
/// must share its geometry and coding style; asdcplib rejects the odd one out
/// rather than writing a file no server can play. The colour labels the
/// codestream cannot carry are written afterwards from `info.colorSpace` —
/// see `copy_picture_color_metadata` for why leaving them unset is not
/// harmless.
///
/// Returns 0 on success, 2 on cancellation, 1 on failure.
int asdcpb_write_jp2k(const char *manifestPath,
                      const char *outPath,
                      ASDCPBPictureInfo info,
                      const ASDCPBCrypto *crypto,
                      ASDCPBProgress progress, void *progressCtx,
                      char *errOut, int errCap);


// MARK: - Immersive audio (carried, never rendered)

/// What kind of essence a track file holds, as far as this bridge cares.
///
/// Deliberately coarser than asdcplib's own list: the app's question is "can I
/// carry this, and what do I call it", not "which of eleven AS-02 flavours is
/// it".
typedef enum {
    ASDCPBEssenceUnknown       = 0,
    ASDCPBEssencePicture       = 1,
    ASDCPBEssenceSound         = 2,
    ASDCPBEssenceTimedText     = 3,
    /// SMPTE-wrapped Dolby Atmos, carried as D-Cinema data. This is what most
    /// "Atmos DCPs" in the field actually are.
    ASDCPBEssenceDolbyAtmos    = 4,
    /// SMPTE ST 2067-201 Immersive Audio Bitstream.
    ASDCPBEssenceIAB           = 5,
    /// D-Cinema data of a kind we do not recognise.
    ASDCPBEssenceData          = 6,
} ASDCPBEssenceKind;

/// Identifies a track file's essence without opening it as any particular
/// type. Returns an `ASDCPBEssenceKind`; `ASDCPBEssenceUnknown` on failure,
/// with `errOut` filled.
int asdcpb_essence_kind(const char *inPath, char *errOut, int errCap);

typedef struct {
    int editRateNum;
    int editRateDen;
    unsigned int containerDuration;   // frames
    int maxChannelCount;              // -1 when the container does not say
    int maxObjectCount;               // -1 when the container does not say
    int firstFrame;                   // alignment with the picture's FFOA
    int atmosVersion;                 // -1 when unknown
    char atmosID[40];                 // UUID of the Atmos project, or empty
    int isEncrypted;
} ASDCPBAtmosInfo;

/// Reads what a Dolby Atmos track file declares about itself. Returns 0 on
/// success.
///
/// AlphaDCP CARRIES immersive audio; it does not render it. The object
/// bitstream needs a licensed renderer to become speaker feeds, so everything
/// here is metadata an operator can check a package against — never a claim
/// that the content has been listened to.
int asdcpb_probe_atmos(const char *inPath,
                       ASDCPBAtmosInfo *infoOut,
                       char *errOut, int errCap);

typedef struct {
    int editRateNum;
    int editRateDen;
    unsigned int frameCount;
    int isEncrypted;
} ASDCPBIABInfo;

/// Reads what an IAB track file declares about itself. Returns 0 on success.
///
/// Needs asdcplib's AS-02 code, which lives in a fourth archive (libas02)
/// alongside libasdcp, libkumu and libcrypto. The vendored ASDCPLib merged
/// only the first three for a while, and the symptom was undefined symbols at
/// link time with nothing to say that a whole archive was missing — see
/// scripts/build-asdcp.sh.
int asdcpb_probe_iab(const char *inPath,
                     ASDCPBIABInfo *infoOut,
                     char *errOut, int errCap);

#ifdef __cplusplus
}
#endif

#endif /* ASDCPBridge_h */
