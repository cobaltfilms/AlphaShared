// SMPTE 430-2 signer certificate chain + XML-dsig signing of CPL/PKL.
// Certificate/RSA work uses OpenSSL (libcrypto, vendored); canonicalization
// uses libxml2's exclusive-c14n (system). Kept separate from the asdcplib
// bridge so the crypto is self-contained.

#include "include/ASDCPBridge.h"

#include <openssl/x509.h>
#include <openssl/x509v3.h>
#include <openssl/pem.h>
#include <openssl/evp.h>
#include <openssl/rsa.h>
#include <openssl/sha.h>
#include <openssl/bn.h>
#include <openssl/rand.h>

#include <libxml/tree.h>
#include <libxml/parser.h>
#include <libxml/c14n.h>
#include <libxml/xpath.h>

#include <algorithm>
#include <string>
#include <vector>
#include <cstdio>
#include <cstring>
#include <strings.h>
#include <ctime>
#include <cctype>
#include <fcntl.h>
#include <sys/stat.h>
#include <unistd.h>

static void sig_error(char *errOut, int errCap, const char *what) {
    if (errOut && errCap > 0) snprintf(errOut, (size_t)errCap, "%s", what);
}

// MARK: - Base64 (no newlines)

static std::string base64(const unsigned char *data, int len) {
    static const char tbl[] = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
    std::string out;
    int i = 0;
    for (; i + 2 < len; i += 3) {
        unsigned v = (data[i] << 16) | (data[i+1] << 8) | data[i+2];
        out += tbl[(v >> 18) & 63]; out += tbl[(v >> 12) & 63];
        out += tbl[(v >> 6) & 63];  out += tbl[v & 63];
    }
    if (i < len) {
        unsigned v = data[i] << 16;
        if (i + 1 < len) v |= data[i+1] << 8;
        out += tbl[(v >> 18) & 63]; out += tbl[(v >> 12) & 63];
        out += (i + 1 < len) ? tbl[(v >> 6) & 63] : '=';
        out += '=';
    }
    return out;
}

// dnQualifier per SMPTE 430-2: base64(SHA-1( DER of the PKCS#1 RSAPublicKey )).
// NOTE: it is the *raw* RSAPublicKey (i2d_PublicKey), NOT the
// SubjectPublicKeyInfo — validators (ClairMeta) recompute it that way.
static std::string dn_qualifier(EVP_PKEY *pkey) {
    unsigned char *der = nullptr;
    int len = i2d_PublicKey(pkey, &der);
    if (len <= 0) return "";
    unsigned char digest[SHA_DIGEST_LENGTH];
    SHA1(der, len, digest);
    OPENSSL_free(der);
    return base64(digest, SHA_DIGEST_LENGTH);
}

// MARK: - Certificate generation

static EVP_PKEY *gen_rsa(int bits) {
    EVP_PKEY_CTX *ctx = EVP_PKEY_CTX_new_id(EVP_PKEY_RSA, nullptr);
    if (!ctx) return nullptr;
    EVP_PKEY *pkey = nullptr;
    if (EVP_PKEY_keygen_init(ctx) <= 0 ||
        EVP_PKEY_CTX_set_rsa_keygen_bits(ctx, bits) <= 0 ||
        EVP_PKEY_keygen(ctx, &pkey) <= 0) {
        EVP_PKEY_CTX_free(ctx);
        return nullptr;
    }
    EVP_PKEY_CTX_free(ctx);
    return pkey;
}

static void add_name(X509_NAME *name, const char *field, const std::string &val) {
    // SMPTE 430-2 requires O/OU/CN/dnQualifier as PrintableString, not UTF8.
    X509_NAME_add_entry_by_txt(name, field, V_ASN1_PRINTABLESTRING,
                               (const unsigned char*)val.c_str(), -1, -1, 0);
}

static void add_ext(X509 *cert, X509 *issuer, int nid, const char *value) {
    X509V3_CTX ctx;
    X509V3_set_ctx(&ctx, issuer ? issuer : cert, cert, nullptr, nullptr, 0);
    X509_EXTENSION *ext = X509V3_EXT_conf_nid(nullptr, &ctx, nid, value);
    if (ext) { X509_add_ext(cert, ext, -1); X509_EXTENSION_free(ext); }
}

// Builds one cert in the chain. `issuerKey/issuerCert` nullptr → self-signed root.
//
// `issued` and `lifetime` are passed in rather than read from the clock here.
// ST 430-2 §6.2 rule 18 requires a child's validity to be CONTAINED within its
// issuer's: the start no earlier and the end no later. Each certificate used to
// call X509_gmtime_adj for itself, so the three were stamped from three separate
// readings of the clock a few milliseconds apart — and whenever those
// milliseconds crossed a second boundary, the leaf's dates landed one second
// after the root's and the chain violated rule 18. It is a narrow race (the
// window is the signing, a few ms), which is what makes it nasty: the chain is
// written once, at install, and every package signed by an unlucky chain
// carries the defect for as long as that chain lives. One timestamp for all
// three removes the race; nesting the lifetimes gives the rule real headroom.
static X509 *make_cert(EVP_PKEY *subjectKey, EVP_PKEY *issuerKey, X509 *issuerCert,
                       const std::string &orgName, const std::string &orgUnit,
                       const std::string &commonName, bool isCA, long serial,
                       int pathLen, time_t issued, long lifetime, time_t latestEnd) {
    X509 *cert = X509_new();
    X509_set_version(cert, 2); // v3
    ASN1_INTEGER_set(X509_get_serialNumber(cert), serial);
    time_t notBefore = issued, notAfter = issued + lifetime;
    if (notAfter > latestEnd) notAfter = latestEnd;
    X509_time_adj_ex(X509_getm_notBefore(cert), 0, 0, &notBefore);
    X509_time_adj_ex(X509_getm_notAfter(cert), 0, 0, &notAfter);
    X509_set_pubkey(cert, subjectKey);

    X509_NAME *subject = X509_NAME_new();
    add_name(subject, "O", orgName);
    add_name(subject, "OU", orgUnit);
    add_name(subject, "CN", commonName);
    add_name(subject, "dnQualifier", dn_qualifier(subjectKey));
    X509_set_subject_name(cert, subject);

    X509_NAME *issuerName = issuerCert ? X509_get_subject_name(issuerCert) : subject;
    X509_set_issuer_name(cert, issuerName);

    if (isCA) {
        char basic[64];
        snprintf(basic, sizeof(basic), "critical,CA:TRUE,pathlen:%d", pathLen);
        add_ext(cert, issuerCert, NID_basic_constraints, basic);
        add_ext(cert, issuerCert, NID_key_usage, "critical,keyCertSign,cRLSign");
    } else {
        add_ext(cert, issuerCert, NID_basic_constraints, "critical,CA:FALSE");
        add_ext(cert, issuerCert, NID_key_usage, "critical,digitalSignature,keyEncipherment");
    }
    add_ext(cert, issuerCert, NID_subject_key_identifier, "hash");
    // "issuer:always" as well as "keyid:always" — this is NOT cosmetic.
    //
    // ST 430-2 §5 requires AuthorityKeyIdentifier in every certificate, root
    // included, AND names AuthorityCertIssuer / AuthorityCertSerialNumber as
    // "the unique identifier for the issuer's certificate". §6.2 rule 14 then
    // says: "Lookup the issuer's certificate using the value of the
    // AuthorityKeyIdentifier attribute. If it is not found, reject the
    // certificate." A server that performs that lookup by issuer-name +
    // serial finds nothing when the extension carries only a key hash.
    //
    // We shipped "keyid:always" alone, and a Doremi refused the show with
    // DBCHECK_CERT_MISSING_AUTHORITYKEY — the extension was present, but the
    // fields it looks the issuer up by were not. Every certificate from a real
    // authority carries all three (Fraunhofer easyDCP, CineCert), and no file
    // validator we have — ClairMeta, dcp_inspect, easyDCP — checks for more
    // than the extension's presence, which is why this passed everything and
    // still would not play.
    add_ext(cert, issuerCert, NID_authority_key_identifier,
            "keyid:always,issuer:always");

    X509_sign(cert, issuerKey ? issuerKey : subjectKey, EVP_sha256());
    X509_NAME_free(subject);
    return cert;
}

// Reuse the key pair already in the store, if there is one.
//
// The leaf certificate IS the operator's KDM recipient identity — they export
// it so a lab can issue KDMs against it — and a KDM names its recipient by
// dnQualifier, which is base64(SHA-1(RSAPublicKey)). That depends on the KEY,
// not on the certificate wrapped around it. So re-issuing certificates around
// the existing keys lets a name-format fix reach every install without
// invalidating a single KDM already in the operator's hands. Generating fresh
// keys here would silently break all of them.
static EVP_PKEY *load_or_gen_key(const std::string &dir, const char *name, int bits) {
    std::string path = dir + "/" + name + ".key";
    if (FILE *f = fopen(path.c_str(), "r")) {
        EVP_PKEY *existing = PEM_read_PrivateKey(f, nullptr, nullptr, nullptr);
        fclose(f);
        if (existing) return existing;   // unreadable/encrypted → fall through
    }
    return gen_rsa(bits);
}

static bool write_pem(const std::string &dir, const char *name,
                      X509 *cert, EVP_PKEY *key) {
    std::string certPath = dir + "/" + name + ".pem";
    FILE *cf = fopen(certPath.c_str(), "w");
    if (!cf) return false;
    PEM_write_X509(cf, cert);
    fclose(cf);
    if (key) {
        // Owner-only from the first byte (security review 2026-12-01, M4):
        // fopen("w") created the private key with the umask's 0644, readable
        // by every account on the Mac. O_NOFOLLOW so a planted link is never
        // written through; fchmod for a key file left 0644 by an older build.
        std::string keyPath = dir + "/" + name + ".key";
        int fd = open(keyPath.c_str(), O_WRONLY | O_CREAT | O_TRUNC | O_NOFOLLOW | O_CLOEXEC, 0600);
        if (fd < 0) return false;
        if (fchmod(fd, 0600) != 0) { close(fd); return false; }
        FILE *kf = fdopen(fd, "w");
        if (!kf) { close(fd); return false; }
        PEM_write_PrivateKey(kf, key, nullptr, nullptr, 0, nullptr, nullptr);
        fclose(kf);
    }
    return true;
}

extern "C"
int asdcpb_generate_signer_chain(const char *outDir,
                                 const char *organization,
                                 char *errOut, int errCap) {
    if (!outDir) return 1;
    std::string org = organization ? organization : "AlphaSub";
    std::string dir = outDir;

    EVP_PKEY *rootKey  = load_or_gen_key(dir, "root", 2048);
    EVP_PKEY *interKey = load_or_gen_key(dir, "intermediate", 2048);
    EVP_PKEY *leafKey  = load_or_gen_key(dir, "leaf", 2048);
    if (!rootKey || !interKey || !leafKey) { sig_error(errOut, errCap, "RSA keygen failed"); return 1; }

    // SMPTE ST 430-2 §5.3.4 puts the role list in the CommonName, before its
    // leftmost period. Authority certs carry no role, which §6.2 rule 8 says is
    // spelled as a leading period; the leaf is a content signer, role "CS".
    // Validity is computed ONCE and nested, not taken per-certificate: see
    // make_cert. Root widest, leaf narrowest, exactly as real chains are built.
    const time_t issued = time(nullptr) - 24 * 60 * 60;   // backdate one day
    const long day = 24L * 60 * 60;
    // Nothing outlives 2037. A validity reaching past 19 January 2038 is past
    // a signed 32-bit time_t, and real servers trip on it: Barco ICMPs reject
    // the CPL with "Invalid CPL signature" (DCP-o-matic forum), two server
    // brands failed DCP-o-matic's long chains, and ClairMeta warns "validity
    // extends past unix timestamp int32 overflow". Fraunhofer's easyDCP chain
    // ends on 28/29/30/31 December 2037 for the same reason — so does this,
    // a day apart per level to keep rule 18's nesting strict.
    //
    // Ten years, not more: ClairMeta 1.6 also warns "Certificate validity
    // extends past 10 years" for any certificate ending more than 3650 days
    // after the moment of the QC, on "field experience" that players refuse
    // longer chains. DCP-o-matic issues exactly ten years. The root ends 3649
    // days after `issued` (itself a day in the past), so it sits under that
    // line at the first QC and every later one. Expired signers are handled
    // by renewal instead of length: DCPSigner reissues the chain around the
    // same keys once the leaf has less than five years left.
    const time_t lastSafe = 2145830400;   // 2037-12-31T00:00:00Z
    const long tenYears = 3650L * day;
    X509 *root  = make_cert(rootKey,  nullptr,  nullptr, org, org + ".ROOT",
                            "." + org + ".ROOT", true, 1, 3, issued, tenYears, lastSafe);
    X509 *inter = make_cert(interKey, rootKey,  root,    org, org + ".INTERMEDIATE",
                            "." + org + ".INTERMEDIATE", true, 2, 2, issued, tenYears - day, lastSafe - day);
    X509 *leaf  = make_cert(leafKey,  interKey, inter,   org, org + ".LEAF",
                            "CS." + org + ".SMPTE.LEAF", false, 3, 0, issued, tenYears - 2 * day, lastSafe - 2 * day);
    if (!root || !inter || !leaf) { sig_error(errOut, errCap, "cert build failed"); return 1; }

    bool ok = write_pem(dir, "root", root, rootKey)
           && write_pem(dir, "intermediate", inter, interKey)
           && write_pem(dir, "leaf", leaf, leafKey);

    X509_free(root); X509_free(inter); X509_free(leaf);
    EVP_PKEY_free(rootKey); EVP_PKEY_free(interKey); EVP_PKEY_free(leafKey);
    if (!ok) { sig_error(errOut, errCap, "writing PEM files failed"); return 1; }
    return 0;
}

// MARK: - XML-dsig signing (SMPTE 430-1/429-8 enveloped signature)

static std::string node_to_c14n(xmlDocPtr doc, xmlNodePtr node) {
    xmlChar *out = nullptr;
    // Exclusive C14N (mode 1), no comments.
    int len = xmlC14NDocDumpMemory(doc, nullptr, XML_C14N_EXCLUSIVE_1_0, nullptr, 0, &out);
    (void)node; (void)len;
    std::string result = out ? (const char*)out : "";
    if (out) xmlFree(out);
    return result;
}

// Inclusive C14N (REC-xml-c14n-20010315) — the algorithm DCI/SMPTE 429-8
// mandates for CPL/PKL CanonicalizationMethod.
static std::string node_to_c14n_inclusive(xmlDocPtr doc) {
    xmlChar *out = nullptr;
    int len = xmlC14NDocDumpMemory(doc, nullptr, XML_C14N_1_0, nullptr, 0, &out);
    (void)len;
    std::string result = out ? (const char*)out : "";
    if (out) xmlFree(out);
    return result;
}

// Visibility callback: a node is in the set iff `target` is an ancestor-or-self.
static int sig_node_visible(void *userData, xmlNodePtr node, xmlNodePtr parent) {
    xmlNodePtr target = (xmlNodePtr)userData;
    xmlNodePtr anchor = (node && node->type == XML_NAMESPACE_DECL) ? parent : node;
    for (xmlNodePtr n = anchor; n; n = n->parent) if (n == target) return 1;
    return 0;
}

// Inclusive C14N of one element subtree IN CONTEXT — so inherited ancestor
// namespaces are rendered on the apex exactly as a re-rooting validator
// (ClairMeta) sees them.
static std::string subtree_c14n_inclusive_incontext(xmlDocPtr doc, xmlNodePtr target) {
    xmlBufferPtr out = xmlBufferCreate();
    xmlOutputBufferPtr buf = xmlOutputBufferCreateBuffer(out, nullptr);
    xmlC14NExecute(doc, sig_node_visible, target, XML_C14N_1_0, nullptr, 0, buf);
    xmlOutputBufferClose(buf);
    std::string s = xmlBufferContent(out)
        ? std::string((const char*)xmlBufferContent(out), xmlBufferLength(out)) : "";
    xmlBufferFree(out);
    // ClairMeta drops empty default-namespace declarations before hashing.
    std::string cleaned;
    size_t pos = 0, found;
    const std::string empty = " xmlns=\"\"";
    while ((found = s.find(empty, pos)) != std::string::npos) {
        cleaned += s.substr(pos, found - pos);
        pos = found + empty.size();
    }
    cleaned += s.substr(pos);
    return cleaned;
}

static xmlNodePtr find_descendant(xmlNodePtr node, const char *localName) {
    for (xmlNodePtr n = node; n; n = n->next) {
        if (n->type == XML_ELEMENT_NODE &&
            xmlStrcmp(n->name, (const xmlChar*)localName) == 0) return n;
        if (n->children) {
            xmlNodePtr found = find_descendant(n->children, localName);
            if (found) return found;
        }
    }
    return nullptr;
}

// The enveloped Reference digest of the whole document. DCI/SMPTE 429-8 uses:
//   Reference DigestMethod = SHA-1   (NOT sha256 — this is the DCI convention)
//   SignatureMethod        = RSA-SHA256
// A SINGLE enveloped-signature transform means the default (inclusive) c14n
// applies. The Signature isn't present yet, so nothing to strip.
static std::string doc_digest_b64(xmlDocPtr doc) {
    xmlChar *out = nullptr;
    int len = xmlC14NDocDumpMemory(doc, nullptr, XML_C14N_1_0, nullptr, 0, &out);
    (void)len;
    std::string c14n = out ? (const char*)out : "";
    if (out) xmlFree(out);
    unsigned char digest[SHA_DIGEST_LENGTH];
    SHA1((const unsigned char*)c14n.c_str(), c14n.size(), digest);
    return base64(digest, SHA_DIGEST_LENGTH);
}

static std::string x509_b64_der(X509 *cert) {
    unsigned char *der = nullptr;
    int len = i2d_X509(cert, &der);
    std::string b64 = base64(der, len);
    OPENSSL_free(der);
    // PEM-style 64-char wrapping for X509Certificate content.
    std::string wrapped;
    for (size_t i = 0; i < b64.size(); i += 64) {
        wrapped += b64.substr(i, 64);
        wrapped += "\n";
    }
    return wrapped;
}

// Issuer DN (RFC 2253) + decimal serial of a certificate.
static void cert_issuer_serial(X509 *cert, std::string &issuer, std::string &serial) {
    BIO *bio = BIO_new(BIO_s_mem());
    X509_NAME_print_ex(bio, X509_get_issuer_name(cert), 0, XN_FLAG_RFC2253);
    char *buf = nullptr; long len = BIO_get_mem_data(bio, &buf);
    issuer.assign(buf, (size_t)len);
    BIO_free(bio);
    ASN1_INTEGER *s = X509_get_serialNumber(cert);
    BIGNUM *bn = ASN1_INTEGER_to_BN(s, nullptr);
    char *dec = bn ? BN_bn2dec(bn) : nullptr;
    serial = dec ? dec : "0";
    if (dec) OPENSSL_free(dec);
    if (bn) BN_free(bn);
}

static std::string xml_escape_min(const std::string &in) {
    std::string o;
    for (char c : in) {
        if (c == '&') o += "&amp;";
        else if (c == '<') o += "&lt;";
        else if (c == '>') o += "&gt;";
        else o += c;
    }
    return o;
}

// A DCI-compliant <X509Data>: issuer/serial pair AND the certificate. SMPTE
// 430-2 validators (EasyDCP, ClairMeta) require BOTH — a bare X509Certificate
// makes them report "Failed to parse x509 certificates".
static std::string x509_data_element(X509 *cert, const char *prefix) {
    std::string iss, ser; cert_issuer_serial(cert, iss, ser);
    std::string p = prefix;
    return "<" + p + "X509Data>"
         + "<" + p + "X509IssuerSerial>"
         + "<" + p + "X509IssuerName>" + xml_escape_min(iss) + "</" + p + "X509IssuerName>"
         + "<" + p + "X509SerialNumber>" + ser + "</" + p + "X509SerialNumber>"
         + "</" + p + "X509IssuerSerial>"
         + "<" + p + "X509Certificate>" + x509_b64_der(cert) + "</" + p + "X509Certificate>"
         + "</" + p + "X509Data>";
}

extern "C"
int asdcpb_sign_xml(const char *xmlPath,
                    const char *leafKeyPath,
                    const char *leafCertPath,
                    const char *interCertPath,
                    const char *rootCertPath,
                    const char *outPath,
                    char *errOut, int errCap) {
    return asdcpb_sign_xml_ex(xmlPath, leafKeyPath, leafCertPath, interCertPath,
                              rootCertPath, outPath, 0, errOut, errCap);
}

int asdcpb_sign_xml_ex(const char *xmlPath,
                       const char *leafKeyPath,
                       const char *leafCertPath,
                       const char *interCertPath,
                       const char *rootCertPath,
                       const char *outPath,
                       int rsaSHA1,
                       char *errOut, int errCap) {
    if (!xmlPath || !leafKeyPath || !outPath) return 1;

    // Load key + certs.
    FILE *kf = fopen(leafKeyPath, "r");
    if (!kf) { sig_error(errOut, errCap, "cannot open signer key"); return 1; }
    EVP_PKEY *leafKey = PEM_read_PrivateKey(kf, nullptr, nullptr, nullptr);
    fclose(kf);
    if (!leafKey) { sig_error(errOut, errCap, "bad signer key"); return 1; }

    auto load_cert = [](const char *path) -> X509* {
        if (!path) return nullptr;
        FILE *f = fopen(path, "r");
        if (!f) return nullptr;
        X509 *c = PEM_read_X509(f, nullptr, nullptr, nullptr);
        fclose(f);
        return c;
    };
    X509 *leaf = load_cert(leafCertPath);
    X509 *inter = load_cert(interCertPath);
    X509 *root = load_cert(rootCertPath);
    if (!leaf) { EVP_PKEY_free(leafKey); sig_error(errOut, errCap, "bad leaf cert"); return 1; }

    // Parse the document to sign.
    //
    // NOT XML_PARSE_NOBLANKS. That flag drops every whitespace-only text node,
    // and since the tree is saved back with format=0 ("write as-is"), it used
    // to emit the whole CPL/PKL as one multi-kilobyte line — unreadable next
    // to easyDCP's and Resolve's output, which is what the generators here
    // already produce before signing.
    //
    // Keeping the blanks is signature-safe because of the ordering below: the
    // Reference digest is taken over this tree BEFORE the Signature element is
    // added, and the tree is written out verbatim afterwards, so the digest
    // covers exactly the octets that ship. A verifier applying the
    // enveloped-signature transform removes only the Signature element and
    // leaves the surrounding whitespace, which is the same tree we digested.
    //
    // Do NOT "fix" the save below to format=1 to compensate: re-indenting
    // after the digest is taken is precisely what would break it.
    xmlDocPtr doc = xmlReadFile(xmlPath, "UTF-8", 0);
    if (!doc) { sig_error(errOut, errCap, "cannot parse XML to sign"); return 1; }

    xmlNodePtr rootNode = xmlDocGetRootElement(doc);
    xmlNsPtr rootNs = rootNode->ns;

    // Issuer distinguished name in RFC 2253 form (SMPTE/EasyDCP expect this,
    // NOT OpenSSL's /O=.../CN=... oneline form).
    std::string issuerName;
    {
        BIO *bio = BIO_new(BIO_s_mem());
        X509_NAME_print_ex(bio, X509_get_issuer_name(leaf), 0, XN_FLAG_RFC2253);
        char *buf = nullptr;
        long len = BIO_get_mem_data(bio, &buf);
        issuerName.assign(buf, (size_t)len);
        BIO_free(bio);
    }
    ASN1_INTEGER *serialAsn = X509_get_serialNumber(leaf);
    BIGNUM *bn = ASN1_INTEGER_to_BN(serialAsn, nullptr);
    char *serialDec = bn ? BN_bn2dec(bn) : nullptr;
    std::string serial = serialDec ? serialDec : "0";
    if (serialDec) OPENSSL_free(serialDec);
    if (bn) BN_free(bn);

    const char *dsNS = "http://www.w3.org/2000/09/xmldsig#";
    // DCI/SMPTE 429-8 mandates INCLUSIVE c14n for the CanonicalizationMethod.
    const char *c14nAlg = "http://www.w3.org/TR/2001/REC-xml-c14n-20010315";

    // <Signer> is part of the SIGNED content — add it before digesting.
    xmlNodePtr signer = xmlNewChild(rootNode, rootNs, (const xmlChar*)"Signer", nullptr);
    xmlNsPtr dsNsPtr = xmlNewNs(signer, (const xmlChar*)dsNS, (const xmlChar*)"dsig");
    xmlNodePtr signerX509 = xmlNewChild(signer, dsNsPtr, (const xmlChar*)"X509Data", nullptr);
    xmlNodePtr issuerSerial = xmlNewChild(signerX509, dsNsPtr, (const xmlChar*)"X509IssuerSerial", nullptr);
    xmlNewChild(issuerSerial, dsNsPtr, (const xmlChar*)"X509IssuerName", (const xmlChar*)issuerName.c_str());
    xmlNewChild(issuerSerial, dsNsPtr, (const xmlChar*)"X509SerialNumber", (const xmlChar*)serial.c_str());

    // Digest = SHA-256 of exclusive-c14n of the doc (Signer present, no Signature yet).
    std::string digest = doc_digest_b64(doc);

    // Build SignedInfo, canonicalize it, sign with RSA-SHA256.
    // Fully dsig-prefixed — DCI validators (EasyDCP) key their X509 extraction
    // on the prefix, and reject signatures whose children fall back to the
    // default namespace ("Failed to parse x509 certificates").
    std::string signedInfo =
        std::string("<dsig:SignedInfo xmlns:dsig=\"") + dsNS + "\">"
        "<dsig:CanonicalizationMethod Algorithm=\"" + c14nAlg + "\"></dsig:CanonicalizationMethod>"
        "<dsig:SignatureMethod Algorithm=\"" + std::string(rsaSHA1
            // InterOp signs RSA-SHA1 (libdcp, easyDCP, ClairMeta's InterOp
            // check); ST 430-3 / SMPTE moved to RSA-SHA256.
            ? "http://www.w3.org/2000/09/xmldsig#rsa-sha1"
            : "http://www.w3.org/2001/04/xmldsig-more#rsa-sha256") + "\"></dsig:SignatureMethod>"
        "<dsig:Reference URI=\"\">"
        "<dsig:Transforms>"
        "<dsig:Transform Algorithm=\"http://www.w3.org/2000/09/xmldsig#enveloped-signature\"></dsig:Transform>"
        "</dsig:Transforms>"
        "<dsig:DigestMethod Algorithm=\"http://www.w3.org/2000/09/xmldsig#sha1\"></dsig:DigestMethod>"
        "<dsig:DigestValue>" + digest + "</dsig:DigestValue>"
        "</dsig:Reference>"
        "</dsig:SignedInfo>";

    // KeyInfo with the certificate chain — each X509Data carries issuer/serial
    // AND the certificate (DCI requirement).
    std::string keyInfo = std::string("<dsig:KeyInfo xmlns:dsig=\"") + dsNS + "\">";
    for (X509 *c : {leaf, inter, root}) {
        if (!c) continue;
        keyInfo += x509_data_element(c, "dsig:");
    }
    keyInfo += "</dsig:KeyInfo>";

    // Embed the Signature with an EMPTY SignatureValue first, so SignedInfo can
    // be canonicalized IN CONTEXT (inherited namespaces present) before signing.
    std::string signature =
        std::string("<dsig:Signature xmlns:dsig=\"") + dsNS + "\">"
        + signedInfo
        + "<dsig:SignatureValue></dsig:SignatureValue>"
        + keyInfo
        + "</dsig:Signature>";
    xmlDocPtr sigDoc = xmlReadMemory(signature.c_str(), (int)signature.size(),
                                     "sig.xml", "UTF-8", XML_PARSE_NOBLANKS);
    if (!sigDoc) {
        xmlFreeDoc(doc); EVP_PKEY_free(leafKey);
        sig_error(errOut, errCap, "signature assembly failed");
        return 1;
    }
    xmlNodePtr sigNode = xmlDocCopyNode(xmlDocGetRootElement(sigDoc), doc, 1);
    xmlFreeDoc(sigDoc);
    xmlAddChild(rootNode, sigNode);

    // Canonicalize the embedded SignedInfo (inclusive, in context) and sign it.
    xmlNodePtr siNode = find_descendant(sigNode->children, "SignedInfo");
    std::string siC14N = siNode ? subtree_c14n_inclusive_incontext(doc, siNode) : "";
    // Sized from the key: EVP_SignFinal writes EVP_PKEY_size bytes, and a
    // fixed 512 overflowed for any key above 4096 bits (security review
    // 2026-12-01, L9) — an imported facility key can be one.
    std::vector<unsigned char> sig((size_t)std::max(EVP_PKEY_size(leafKey), 1));
    unsigned int sigLen = 0;
    EVP_MD_CTX *mdctx = EVP_MD_CTX_new();
    bool signOK = siNode && mdctx && EVP_PKEY_size(leafKey) > 0
        && EVP_SignInit(mdctx, rsaSHA1 ? EVP_sha1() : EVP_sha256()) == 1
        && EVP_SignUpdate(mdctx, siC14N.c_str(), siC14N.size()) == 1
        && EVP_SignFinal(mdctx, sig.data(), &sigLen, leafKey) == 1;
    if (mdctx) EVP_MD_CTX_free(mdctx);
    if (!signOK) {
        xmlFreeDoc(doc); EVP_PKEY_free(leafKey);
        sig_error(errOut, errCap, "RSA signing failed");
        return 1;
    }
    std::string sigValue = base64(sig.data(), sigLen);
    // Fill in the now-computed SignatureValue.
    xmlNodePtr svNode = find_descendant(sigNode->children, "SignatureValue");
    if (svNode) xmlNodeSetContent(svNode, (const xmlChar*)sigValue.c_str());

    int saved = xmlSaveFormatFileEnc(outPath, doc, "UTF-8", 0);
    xmlFreeDoc(doc);
    EVP_PKEY_free(leafKey);
    if (leaf) X509_free(leaf);
    if (inter) X509_free(inter);
    if (root) X509_free(root);
    if (saved < 0) { sig_error(errOut, errCap, "cannot write signed XML"); return 1; }
    return 0;
}

// MARK: - KDM (SMPTE 430-1 wrapped in 430-3 ETM)

// The 430-1 cipher-block structure ID (SMPTE ST 430-1 Table 6, fixed value).
static const unsigned char kKDMStructureID[16] = {
    0xf1,0xdc,0x12,0x44,0x60,0x16,0x9a,0x0e,
    0x85,0xbc,0x30,0x06,0x42,0xf8,0x66,0xab
};

static int hexval(char c) {
    if (c >= '0' && c <= '9') return c - '0';
    if (c >= 'a' && c <= 'f') return c - 'a' + 10;
    if (c >= 'A' && c <= 'F') return c - 'A' + 10;
    return -1;
}

// Parses a UUID into 16 bytes: "urn:uuid:" (any case) or nothing, then
// either the 8-4-4-4-12 form or 32 bare hex digits — and then the END of the
// string.
//
// It used to stop after 32 hex digits and return true whatever followed, and
// skip a dash anywhere. The KDM builder then wrote the caller's ORIGINAL
// string into the document, so "urn:uuid:<id></KeyId><Injected/>…" passed
// this check and its tail landed in a KDM signed by the operator (security
// review 2026-12-02, M-1).
static bool uuid_to_bytes(const char *s, unsigned char out[16]) {
    if (!s) return false;
    const char *p = s;
    if (strncasecmp(p, "urn:uuid:", 9) == 0) p += 9;
    const size_t len = strlen(p);
    const bool dashed = (len == 36);
    if (!dashed && len != 32) return false;
    int n = 0;
    for (size_t i = 0; i < len;) {
        if (dashed && (i == 8 || i == 13 || i == 18 || i == 23)) {
            if (p[i] != '-') return false;
            ++i;
            continue;
        }
        // Every group has an even number of digits, so a pair never
        // straddles a dash and p[i + 1] is inside the string.
        int hi = hexval(p[i]), lo = hexval(p[i + 1]);
        if (hi < 0 || lo < 0 || n >= 16) return false;
        out[n++] = (unsigned char)((hi << 4) | lo);
        i += 2;
    }
    return n == 16;
}

// "urn:uuid:" + lower-case 8-4-4-4-12, rebuilt from the bytes: what goes into
// a document is never the string the caller passed.
static std::string urn_from_bytes(const unsigned char b[16]) {
    char buf[64];
    snprintf(buf, sizeof(buf),
        "urn:uuid:%02x%02x%02x%02x-%02x%02x-%02x%02x-%02x%02x-%02x%02x%02x%02x%02x%02x",
        b[0],b[1],b[2],b[3],b[4],b[5],b[6],b[7],
        b[8],b[9],b[10],b[11],b[12],b[13],b[14],b[15]);
    return std::string(buf);
}

// The ST 430-1 key types. MDIK/MDAK/MDSK are what this package writes; a KDM
// from elsewhere may also carry auxiliary-data (MDEK) and forensic-marking
// (FMIK/FMAK) keys.
static bool known_key_type(const char *kt) {
    if (!kt) return false;
    static const char *const known[] = {"MDIK", "MDAK", "MDSK", "MDEK", "FMIK", "FMAK"};
    for (const char *k : known) if (strcmp(kt, k) == 0) return true;
    return false;
}

// "2026-01-01T00:00:00+00:00" exactly: digits where digits go, the
// separators where they go. The two strings are copied verbatim into the
// cipher block and the document.
static bool valid_validity(const char *s) {
    if (!s || strlen(s) != 25) return false;
    static const char shape[] = "dddd-dd-ddTdd:dd:dd*dd:dd";
    for (int i = 0; i < 25; ++i) {
        const char c = s[i], want = shape[i];
        if (want == 'd') { if (c < '0' || c > '9') return false; }
        else if (want == '*') { if (c != '+' && c != '-') return false; }
        else if (c != want) return false;
    }
    return true;
}

// Exactly 2 × nbytes hex digits — no more, no fewer.
static bool hex_to_bytes(const char *hex, unsigned char *out, size_t nbytes) {
    if (!hex || strlen(hex) != nbytes * 2) return false;
    for (size_t i = 0; i < nbytes; ++i) {
        int hi = hexval(hex[i*2]); int lo = hexval(hex[i*2+1]);
        if (hi < 0 || lo < 0) return false;
        out[i] = (unsigned char)((hi << 4) | lo);
    }
    return true;
}

static std::string random_uuid_urn() {
    unsigned char b[16];
    RAND_bytes(b, 16);
    b[6] = (unsigned char)((b[6] & 0x0f) | 0x40); // version 4
    b[8] = (unsigned char)((b[8] & 0x3f) | 0x80); // variant
    char buf[64];
    snprintf(buf, sizeof(buf),
        "urn:uuid:%02x%02x%02x%02x-%02x%02x-%02x%02x-%02x%02x-%02x%02x%02x%02x%02x%02x",
        b[0],b[1],b[2],b[3],b[4],b[5],b[6],b[7],
        b[8],b[9],b[10],b[11],b[12],b[13],b[14],b[15]);
    return std::string(buf);
}

static std::string name_rfc2253(X509_NAME *name) {
    BIO *bio = BIO_new(BIO_s_mem());
    X509_NAME_print_ex(bio, name, 0, XN_FLAG_RFC2253);
    char *buf = nullptr;
    long len = BIO_get_mem_data(bio, &buf);
    std::string s(buf, (size_t)len);
    BIO_free(bio);
    return s;
}

static std::string serial_dec(X509 *cert) {
    ASN1_INTEGER *serialAsn = X509_get_serialNumber(cert);
    BIGNUM *bn = ASN1_INTEGER_to_BN(serialAsn, nullptr);
    char *dec = bn ? BN_bn2dec(bn) : nullptr;
    std::string s = dec ? dec : "0";
    if (dec) OPENSSL_free(dec);
    if (bn) BN_free(bn);
    return s;
}

// The DCI "assume trust" thumbprint: Base64(SHA-1(zero-length input)).
// ISDCF Doc 5 §1 — the DeviceList value that makes a KDM "Modified
// Transitional 1", the formulation that works on both Interop and SMPTE
// ST 429-2 systems.
static const char *const kAssumeTrustThumbprint = "2jmj7l5rSw0yVb/vlWAYkK/YBwk=";

// Kept for the not-yet-exposed "Multiple Modified Transitional 1" formulation,
// which lists the real SPB thumbprints for multi-SPB / Special Auditorium setups.
__attribute__((unused))
static std::string cert_thumbprint_b64(X509 *cert) {
    unsigned char *der = nullptr;
    int len = i2d_X509(cert, &der);
    unsigned char digest[SHA_DIGEST_LENGTH];
    SHA1(der, len, digest);
    OPENSSL_free(der);
    return base64(digest, SHA_DIGEST_LENGTH);
}

// XML-escape for text content going into element bodies.
static std::string xml_escape(const std::string &in) {
    std::string out;
    for (char c : in) {
        switch (c) {
            case '&': out += "&amp;"; break;
            case '<': out += "&lt;"; break;
            case '>': out += "&gt;"; break;
            default: out += c;
        }
    }
    return out;
}

// Base64 wrapped at 76 chars/line — SMPTE 430-3 8.1 (RFC 2045) requires it
// for CipherValue; EasyDCP rejects single-line values.
static std::string wrap76(const std::string &b64) {
    std::string out;
    for (size_t i = 0; i < b64.size(); i += 76) {
        if (i) out += "\n";
        out += b64.substr(i, 76);
    }
    return out;
}

static std::string sha256_b64(const std::string &data) {
    unsigned char digest[SHA256_DIGEST_LENGTH];
    SHA256((const unsigned char*)data.c_str(), data.size(), digest);
    return base64(digest, SHA256_DIGEST_LENGTH);
}

static xmlNodePtr find_child_by_id(xmlNodePtr parent, const char *id) {
    for (xmlNodePtr n = parent->children; n; n = n->next) {
        if (n->type != XML_ELEMENT_NODE) continue;
        xmlChar *v = xmlGetProp(n, (const xmlChar*)"Id");
        bool match = v && xmlStrcmp(v, (const xmlChar*)id) == 0;
        if (v) xmlFree(v);
        if (match) return n;
    }
    return nullptr;
}

extern "C"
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
                        char *errOut, int errCap) {
    if (!recipientCertPath || !signerLeafKeyPath || !signerLeafCertPath ||
        !cplId || !notValidBefore || !notValidAfter || !outPath || keyCount < 1) {
        sig_error(errOut, errCap, "missing KDM parameter");
        return 1;
    }
    if (!valid_validity(notValidBefore) || !valid_validity(notValidAfter)) {
        sig_error(errOut, errCap, "validity dates must be 25-char ISO 8601");
        return 1;
    }

    auto load_cert = [](const char *path) -> X509* {
        if (!path) return nullptr;
        FILE *f = fopen(path, "r");
        if (!f) return nullptr;
        X509 *c = PEM_read_X509(f, nullptr, nullptr, nullptr);
        fclose(f);
        return c;
    };

    X509 *recip = load_cert(recipientCertPath);
    if (!recip) { sig_error(errOut, errCap, "bad recipient certificate"); return 1; }
    X509 *signerLeaf = load_cert(signerLeafCertPath);
    X509 *signerInter = load_cert(signerInterCertPath);
    X509 *signerRoot = load_cert(signerRootCertPath);
    if (!signerLeaf) { X509_free(recip); sig_error(errOut, errCap, "bad signer certificate"); return 1; }

    FILE *kf = fopen(signerLeafKeyPath, "r");
    EVP_PKEY *signerKey = kf ? PEM_read_PrivateKey(kf, nullptr, nullptr, nullptr) : nullptr;
    if (kf) fclose(kf);
    if (!signerKey) {
        X509_free(recip); X509_free(signerLeaf);
        if (signerInter) X509_free(signerInter);
        if (signerRoot) X509_free(signerRoot);
        sig_error(errOut, errCap, "bad signer key");
        return 1;
    }

    EVP_PKEY *recipPub = X509_get_pubkey(recip);
    if (!recipPub) {
        X509_free(recip); X509_free(signerLeaf); EVP_PKEY_free(signerKey);
        sig_error(errOut, errCap, "recipient cert has no public key");
        return 1;
    }

    // Recipient identity.
    std::string recipIssuer = name_rfc2253(X509_get_issuer_name(recip));
    std::string recipSerial = serial_dec(recip);
    std::string recipSubject = name_rfc2253(X509_get_subject_name(recip));
    // The DeviceList (TDL) is NOT the recipient list — Recipient/X509IssuerSerial
    // below is what targets one media block. Putting the recipient's own
    // thumbprint here is ISDCF Doc 5 "Transitional 1": DEPRECATED, Interop-only,
    // and "WILL NOT WORK on most DCI-compliant systems". A DeviceList check
    // failure rejects playback in ALL cases (Doc 5 §3.1), which is exactly how
    // it fails in the field. Emit "Modified Transitional 1" instead — the DCI
    // "assume trust" thumbprint, i.e. Base64(SHA-1("")) — which is what easyDCP
    // and libdcp ship and what works with both Interop and SMPTE ST 429-2 content.
    // Multi-SPB / Special Auditorium setups need "Multiple Modified Transitional 1"
    // (two or more real SPB thumbprints) — not yet exposed.
    // Signer identity + thumbprint (goes into every cipher block).
    std::string signerIssuer = name_rfc2253(X509_get_issuer_name(signerLeaf));
    std::string signerSerial = serial_dec(signerLeaf);
    unsigned char signerThumb[SHA_DIGEST_LENGTH];
    {
        unsigned char *der = nullptr; int len = i2d_X509(signerLeaf, &der);
        SHA1(der, len, signerThumb); OPENSSL_free(der);
    }

    unsigned char cplBytes[16];
    if (!uuid_to_bytes(cplId, cplBytes)) {
        X509_free(recip); X509_free(signerLeaf); EVP_PKEY_free(signerKey); EVP_PKEY_free(recipPub);
        sig_error(errOut, errCap, "bad CPL id");
        return 1;
    }

    const char *ETM_NS = "http://www.smpte-ra.org/schemas/430-3/2006/ETM";
    const char *DS_NS  = "http://www.w3.org/2000/09/xmldsig#";
    const char *ENC_NS = "http://www.w3.org/2001/04/xmlenc#";
    const char *KDM_NS = "http://www.smpte-ra.org/schemas/430-1/2006/KDM";
    const char *OAEP = "http://www.w3.org/2001/04/xmlenc#rsa-oaep-mgf1p";

    // IssueDate (now, UTC) in 25-char form.
    char issueDate[40];
    {
        time_t now = time(nullptr);
        struct tm g; gmtime_r(&now, &g);
        strftime(issueDate, sizeof(issueDate), "%Y-%m-%dT%H:%M:%S+00:00", &g);
    }
    std::string messageId = random_uuid_urn();
    std::string deviceListId = random_uuid_urn();
    std::string title = contentTitle && *contentTitle ? contentTitle : "Untitled";
    std::string annotation = annotationText && *annotationText
        ? annotationText : ("KDM for " + title);

    // Encrypt each content key into its 138-byte cipher block, RSA-OAEP wrap.
    std::vector<std::string> cipherValues;
    std::string keyIdListXML, typedKeyListXML;
    for (int i = 0; i < keyCount; ++i) {
        const ASDCPBKDMKey &k = keys[i];
        unsigned char keyId[16], keyData[16];
        // Every field is checked whole and nothing the caller passed is
        // written as given: the KeyId goes in rebuilt from its bytes, the key
        // type only if it is one of the six 430-1 names.
        const char *keyType = k.keyType ? k.keyType : "MDIK";
        if (!uuid_to_bytes(k.keyIdUUID, keyId) || !hex_to_bytes(k.keyHex, keyData, 16)
            || !known_key_type(keyType)) {
            X509_free(recip); X509_free(signerLeaf); EVP_PKEY_free(signerKey); EVP_PKEY_free(recipPub);
            sig_error(errOut, errCap, "bad key id, key hex or key type");
            return 1;
        }
        char kt[5] = {0};
        memcpy(kt, keyType, 4);

        unsigned char block[138];
        size_t off = 0;
        memcpy(block + off, kKDMStructureID, 16); off += 16;
        memcpy(block + off, signerThumb, 20);     off += 20;
        memcpy(block + off, cplBytes, 16);         off += 16;
        memcpy(block + off, kt, 4);                off += 4;
        memcpy(block + off, keyId, 16);            off += 16;
        memcpy(block + off, notValidBefore, 25);   off += 25;
        memcpy(block + off, notValidAfter, 25);    off += 25;
        memcpy(block + off, keyData, 16);          off += 16; // == 138

        EVP_PKEY_CTX *ectx = EVP_PKEY_CTX_new(recipPub, nullptr);
        size_t outlen = 0;
        bool encOK = ectx
            && EVP_PKEY_encrypt_init(ectx) == 1
            && EVP_PKEY_CTX_set_rsa_padding(ectx, RSA_PKCS1_OAEP_PADDING) == 1
            && EVP_PKEY_encrypt(ectx, nullptr, &outlen, block, 138) == 1;
        std::vector<unsigned char> ct(outlen);
        if (encOK) encOK = EVP_PKEY_encrypt(ectx, ct.data(), &outlen, block, 138) == 1;
        if (ectx) EVP_PKEY_CTX_free(ectx);
        if (!encOK) {
            X509_free(recip); X509_free(signerLeaf); EVP_PKEY_free(signerKey); EVP_PKEY_free(recipPub);
            sig_error(errOut, errCap, "RSA-OAEP wrap failed");
            return 1;
        }
        cipherValues.push_back(base64(ct.data(), (int)outlen));

        std::string keyIdUrn = urn_from_bytes(keyId);
        // Reference KDMs (Clipster) omit the KeyType@scope attribute.
        typedKeyListXML += std::string("<TypedKeyId><KeyType>")
            + std::string(kt) + "</KeyType><KeyId>" + keyIdUrn
            + "</KeyId></TypedKeyId>";
    }

    // AuthenticatedPrivate: one enc:EncryptedKey per key, same order.
    // Per the reference (Clipster/DCI) KDM form, an EncryptedKey holds ONLY
    // EncryptionMethod + CipherData — NO KeyInfo. Adding a recipient KeyInfo
    // (X509IssuerSerial, no certificate) makes EasyDCP's x509 parser fail
    // ("Failed to parse x509 certificates"). The recipient is identified by
    // the AuthorizedDeviceInfo thumbprint; the projector decrypts with its own
    // private key. CipherValue base64 is wrapped at 76 (430-3 8.1 / RFC 2045).
    std::string privXML =
        std::string("<AuthenticatedPrivate Id=\"ID_AuthenticatedPrivate\">");
    for (size_t i = 0; i < cipherValues.size(); ++i) {
        privXML += std::string("<enc:EncryptedKey><enc:EncryptionMethod Algorithm=\"")
            + OAEP + "\"></enc:EncryptionMethod>"
            + "<enc:CipherData><enc:CipherValue>" + wrap76(cipherValues[i])
            + "</enc:CipherValue></enc:CipherData></enc:EncryptedKey>";
    }
    privXML += "</AuthenticatedPrivate>";

    // AuthenticatedPublic.
    std::string cplUrn = urn_from_bytes(cplBytes);
    std::string pubXML =
        std::string("<AuthenticatedPublic Id=\"ID_AuthenticatedPublic\">")
        + "<MessageId>" + messageId + "</MessageId>"
        + "<MessageType>http://www.smpte-ra.org/430-1/2006/KDM#kdm-key-type</MessageType>"
        + "<AnnotationText>" + xml_escape(annotation) + "</AnnotationText>"
        + "<IssueDate>" + issueDate + "</IssueDate>"
        + "<Signer><dsig:X509IssuerName>" + xml_escape(signerIssuer) + "</dsig:X509IssuerName>"
        + "<dsig:X509SerialNumber>" + signerSerial + "</dsig:X509SerialNumber></Signer>"
        + "<RequiredExtensions><KDMRequiredExtensions xmlns=\"" + KDM_NS + "\">"
        + "<Recipient><X509IssuerSerial>"
        + "<dsig:X509IssuerName>" + xml_escape(recipIssuer) + "</dsig:X509IssuerName>"
        + "<dsig:X509SerialNumber>" + recipSerial + "</dsig:X509SerialNumber>"
        + "</X509IssuerSerial><X509SubjectName>" + xml_escape(recipSubject) + "</X509SubjectName></Recipient>"
        + "<CompositionPlaylistId>" + cplUrn + "</CompositionPlaylistId>"
        + "<ContentTitleText>" + xml_escape(title) + "</ContentTitleText>"
        + "<ContentKeysNotValidBefore>" + std::string(notValidBefore) + "</ContentKeysNotValidBefore>"
        + "<ContentKeysNotValidAfter>" + std::string(notValidAfter) + "</ContentKeysNotValidAfter>"
        + "<AuthorizedDeviceInfo><DeviceListIdentifier>" + deviceListId + "</DeviceListIdentifier>"
        + "<DeviceListDescription>Assume Trust TDL</DeviceListDescription>"
        + "<DeviceList><CertificateThumbprint>" + kAssumeTrustThumbprint + "</CertificateThumbprint></DeviceList>"
        + "</AuthorizedDeviceInfo>"
        + "<KeyIdList>" + typedKeyListXML + "</KeyIdList>"
        + "</KDMRequiredExtensions></RequiredExtensions>"
        + "<NonCriticalExtensions></NonCriticalExtensions>"
        + "</AuthenticatedPublic>";

    std::string etm =
        std::string("<DCinemaSecurityMessage xmlns=\"") + ETM_NS
        + "\" xmlns:dsig=\"" + DS_NS + "\" xmlns:enc=\"" + ENC_NS + "\">"
        + pubXML + privXML + "</DCinemaSecurityMessage>";

    xmlDocPtr doc = xmlReadMemory(etm.c_str(), (int)etm.size(), "kdm.xml", "UTF-8", XML_PARSE_NOBLANKS);
    if (!doc) {
        X509_free(recip); X509_free(signerLeaf); EVP_PKEY_free(signerKey); EVP_PKEY_free(recipPub);
        if (signerInter) X509_free(signerInter); if (signerRoot) X509_free(signerRoot);
        sig_error(errOut, errCap, "KDM XML assembly failed");
        return 1;
    }
    xmlNodePtr rootNode = xmlDocGetRootElement(doc);
    xmlNodePtr pubNode = find_child_by_id(rootNode, "ID_AuthenticatedPublic");
    xmlNodePtr privNode = find_child_by_id(rootNode, "ID_AuthenticatedPrivate");
    if (!pubNode || !privNode) {
        xmlFreeDoc(doc);
        X509_free(recip); X509_free(signerLeaf); EVP_PKEY_free(signerKey); EVP_PKEY_free(recipPub);
        if (signerInter) X509_free(signerInter); if (signerRoot) X509_free(signerRoot);
        sig_error(errOut, errCap, "KDM sections not found");
        return 1;
    }

    // Reference digests: SHA-256 of the inclusive in-context c14n of each
    // authenticated subtree (DCI/430-3 convention — no Transforms declared, so
    // default inclusive c14n applies; the docs carry no comments, making
    // with/without-comments identical bytes).
    std::string pubDigest = sha256_b64(subtree_c14n_inclusive_incontext(doc, pubNode));
    std::string privDigest = sha256_b64(subtree_c14n_inclusive_incontext(doc, privNode));

    // DCI KDM signature form: inclusive c14n (matches what we compute — no
    // comments — and the CPL/PKL form EasyDCP already accepts), RSA-SHA256,
    // per-reference SHA-256 digests. Every signature element REDECLARES
    // xmlns:dsig: some validators (EasyDCP) re-parse the SignedInfo/KeyInfo
    // subtree in isolation to extract certs and won't inherit the prefix from
    // ancestors — a KeyInfo that only inherits dsig yields "Failed to parse
    // x509 certificates" even when structurally identical to a working CPL.
    const char *c14nAlg = "http://www.w3.org/TR/2001/REC-xml-c14n-20010315";
    std::string signedInfo =
        std::string("<dsig:SignedInfo xmlns:dsig=\"") + DS_NS + "\">"
        + "<dsig:CanonicalizationMethod Algorithm=\"" + c14nAlg + "\"></dsig:CanonicalizationMethod>"
        + "<dsig:SignatureMethod Algorithm=\"http://www.w3.org/2001/04/xmldsig-more#rsa-sha256\"></dsig:SignatureMethod>"
        + "<dsig:Reference URI=\"#ID_AuthenticatedPublic\">"
        + "<dsig:DigestMethod Algorithm=\"http://www.w3.org/2001/04/xmlenc#sha256\"></dsig:DigestMethod>"
        + "<dsig:DigestValue>" + pubDigest + "</dsig:DigestValue></dsig:Reference>"
        + "<dsig:Reference URI=\"#ID_AuthenticatedPrivate\">"
        + "<dsig:DigestMethod Algorithm=\"http://www.w3.org/2001/04/xmlenc#sha256\"></dsig:DigestMethod>"
        + "<dsig:DigestValue>" + privDigest + "</dsig:DigestValue></dsig:Reference>"
        + "</dsig:SignedInfo>";

    std::string keyInfo = std::string("<dsig:KeyInfo xmlns:dsig=\"") + DS_NS + "\">";
    for (X509 *c : {signerLeaf, signerInter, signerRoot}) {
        if (!c) continue;
        keyInfo += x509_data_element(c, "dsig:");
    }
    keyInfo += "</dsig:KeyInfo>";

    // Embed with an EMPTY SignatureValue first so SignedInfo canonicalizes in
    // context (dsig prefix declaration inherited from the ETM root); then sign
    // the embedded SignedInfo and fill the value — same flow as CPL/PKL.
    std::string signature =
        std::string("<dsig:Signature xmlns:dsig=\"") + DS_NS + "\">"
        + signedInfo
        + "<dsig:SignatureValue></dsig:SignatureValue>"
        + keyInfo + "</dsig:Signature>";

    xmlDocPtr sigDoc = xmlReadMemory(signature.c_str(), (int)signature.size(),
                                     "sig.xml", "UTF-8", XML_PARSE_NOBLANKS);
    if (!sigDoc) {
        xmlFreeDoc(doc);
        X509_free(recip); X509_free(signerLeaf); EVP_PKEY_free(signerKey); EVP_PKEY_free(recipPub);
        if (signerInter) X509_free(signerInter); if (signerRoot) X509_free(signerRoot);
        sig_error(errOut, errCap, "KDM signature assembly failed");
        return 1;
    }
    xmlNodePtr sigNode = xmlDocCopyNode(xmlDocGetRootElement(sigDoc), doc, 1);
    xmlFreeDoc(sigDoc);
    xmlAddChild(rootNode, sigNode);

    xmlNodePtr siNode = find_descendant(sigNode->children, "SignedInfo");
    std::string siC14N = siNode ? subtree_c14n_inclusive_incontext(doc, siNode) : "";
    // Sized from the key, as in asdcpb_sign_xml_ex (L9).
    std::vector<unsigned char> sig((size_t)std::max(EVP_PKEY_size(signerKey), 1));
    unsigned int sigLen = 0;
    EVP_MD_CTX *mdctx = EVP_MD_CTX_new();
    bool signOK = siNode && mdctx && EVP_PKEY_size(signerKey) > 0
        && EVP_SignInit(mdctx, EVP_sha256()) == 1
        && EVP_SignUpdate(mdctx, siC14N.c_str(), siC14N.size()) == 1
        && EVP_SignFinal(mdctx, sig.data(), &sigLen, signerKey) == 1;
    if (mdctx) EVP_MD_CTX_free(mdctx);
    if (!signOK) {
        xmlFreeDoc(doc);
        X509_free(recip); X509_free(signerLeaf); EVP_PKEY_free(signerKey); EVP_PKEY_free(recipPub);
        if (signerInter) X509_free(signerInter); if (signerRoot) X509_free(signerRoot);
        sig_error(errOut, errCap, "KDM signing failed");
        return 1;
    }
    std::string sigValue = base64(sig.data(), sigLen);
    xmlNodePtr svNode = find_descendant(sigNode->children, "SignatureValue");
    if (svNode) xmlNodeSetContent(svNode, (const xmlChar*)wrap76(sigValue).c_str());

    int saved = xmlSaveFormatFileEnc(outPath, doc, "UTF-8", 0);
    xmlFreeDoc(doc);
    X509_free(recip); X509_free(signerLeaf); EVP_PKEY_free(signerKey); EVP_PKEY_free(recipPub);
    if (signerInter) X509_free(signerInter);
    if (signerRoot) X509_free(signerRoot);
    if (saved < 0) { sig_error(errOut, errCap, "cannot write KDM"); return 1; }
    return 0;
}

// MARK: - KDM cipher-block decryption (mirror of the wrap above)

static int b64val(char c) {
    if (c >= 'A' && c <= 'Z') return c - 'A';
    if (c >= 'a' && c <= 'z') return c - 'a' + 26;
    if (c >= '0' && c <= '9') return c - '0' + 52;
    if (c == '+') return 62;
    if (c == '/') return 63;
    return -1;
}

// Decodes base64, ignoring whitespace (430-3 wraps CipherValue at 76 chars).
static bool base64_decode(const char *s, std::vector<unsigned char> &out) {
    if (!s) return false;
    int acc = 0, bits = 0;
    for (const char *p = s; *p; ++p) {
        if (*p == '=') break;
        int v = b64val(*p);
        if (v < 0) {
            if (*p == '\n' || *p == '\r' || *p == ' ' || *p == '\t') continue;
            return false;
        }
        acc = (acc << 6) | v;
        bits += 6;
        if (bits >= 8) {
            bits -= 8;
            out.push_back((unsigned char)((acc >> bits) & 0xff));
        }
    }
    return !out.empty();
}

extern "C"
int asdcpb_rsa_oaep_decrypt(const char *privKeyPath,
                            const char *cipherB64,
                            unsigned char *plainOut, int plainCap,
                            int *plainLenOut,
                            char *errOut, int errCap) {
    if (!privKeyPath || !cipherB64 || !plainOut || !plainLenOut) return 1;

    FILE *kf = fopen(privKeyPath, "r");
    EVP_PKEY *key = kf ? PEM_read_PrivateKey(kf, nullptr, nullptr, nullptr) : nullptr;
    if (kf) fclose(kf);
    if (!key) { sig_error(errOut, errCap, "cannot read the private key"); return 1; }

    std::vector<unsigned char> cipher;
    if (!base64_decode(cipherB64, cipher)) {
        EVP_PKEY_free(key);
        sig_error(errOut, errCap, "bad CipherValue base64");
        return 1;
    }

    EVP_PKEY_CTX *ctx = EVP_PKEY_CTX_new(key, nullptr);
    size_t outlen = 0;
    bool ok = ctx
        && EVP_PKEY_decrypt_init(ctx) == 1
        && EVP_PKEY_CTX_set_rsa_padding(ctx, RSA_PKCS1_OAEP_PADDING) == 1
        && EVP_PKEY_decrypt(ctx, nullptr, &outlen, cipher.data(), cipher.size()) == 1;
    if (ok && (int)outlen > plainCap) ok = false;
    if (ok) ok = EVP_PKEY_decrypt(ctx, plainOut, &outlen, cipher.data(), cipher.size()) == 1;
    if (ctx) EVP_PKEY_CTX_free(ctx);
    EVP_PKEY_free(key);
    if (!ok) {
        sig_error(errOut, errCap,
                  "RSA-OAEP decrypt failed — the block was not encrypted to this key");
        return 1;
    }
    *plainLenOut = (int)outlen;
    return 0;
}
