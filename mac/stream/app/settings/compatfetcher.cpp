// Antcloud fork modification: see MODIFICATIONS.md in the distributed source archive.
#include "compatfetcher.h"
#include "path.h"

#include <QNetworkReply>
#include <QRegularExpression>
#include <QSettings>

#define COMPAT_VERSION "v1"
#define COMPAT_KEY "latestsupportedversion-"

// The endpoint answers with one dotted-numeric GFE version ("7.1.431.0").
// Anything longer or differently shaped is a malformed response, not data.
static const int COMPAT_MAX_BYTES = 32;

bool CompatFetcher::isCompatibleVersionString(const QString& value)
{
    if (value.isEmpty() || value.length() > COMPAT_MAX_BYTES) {
        return false;
    }

    static const QRegularExpression versionRe(QStringLiteral("^\\d{1,5}(\\.\\d{1,5}){1,3}$"));
    return versionRe.match(value).hasMatch();
}

bool CompatFetcher::isHttpsUrl(const QUrl& url)
{
    return url.isValid() &&
            url.scheme() == QStringLiteral("https") &&
            !url.host().isEmpty() &&
            url.userInfo().isEmpty() &&
            (url.port() == -1 || url.port() == 443);
}

CompatFetcher::CompatFetcher(QObject *parent) :
    QObject(parent)
{
    m_Nam = new QNetworkAccessManager(this);

    // Never communicate over HTTP
    m_Nam->setStrictTransportSecurityEnabled(true);

    // Allow HTTP redirects
    m_Nam->setRedirectPolicy(QNetworkRequest::NoLessSafeRedirectPolicy);

    connect(m_Nam, &QNetworkAccessManager::finished,
            this, &CompatFetcher::handleCompatInfoFetched);
}

void CompatFetcher::start()
{
    if (!m_Nam) {
        Q_ASSERT(m_Nam);
        return;
    }

#if QT_VERSION >= QT_VERSION_CHECK(5, 14, 0) && QT_VERSION < QT_VERSION_CHECK(5, 15, 1) && !defined(QT_NO_BEARERMANAGEMENT)
    // HACK: Set network accessibility to work around QTBUG-80947 (introduced in Qt 5.14.0 and fixed in Qt 5.15.1)
    QT_WARNING_PUSH
    QT_WARNING_DISABLE_DEPRECATED
    m_Nam->setNetworkAccessible(QNetworkAccessManager::Accessible);
    QT_WARNING_POP
#endif

    QUrl url("https://antcloud-stream.org/compatibility/" COMPAT_VERSION);
    QNetworkRequest request(url);

#if QT_VERSION >= QT_VERSION_CHECK(5, 15, 0)
    request.setAttribute(QNetworkRequest::Http2AllowedAttribute, true);
#else
    request.setAttribute(QNetworkRequest::HTTP2AllowedAttribute, true);
#endif

    // We'll get a callback when this is finished
    m_Nam->get(request);
}

bool CompatFetcher::isGfeVersionSupported(QString gfeVersion)
{
    QSettings settings;

    if (gfeVersion.trimmed().isEmpty()) {
        // If we don't have a GFE version, just allow it
        return true;
    }

    QString latestSupportedVersion = settings.value(COMPAT_KEY COMPAT_VERSION).toString();
    if (latestSupportedVersion.isEmpty()) {
        // We don't have compat data yet, so just assume it's supported
        return true;
    }

    QStringList latestSupportedVersionQuad = latestSupportedVersion.split('.');
    QStringList gfeVersionQuad = gfeVersion.split('.');

    if (gfeVersionQuad.count() <= 1) {
        qWarning() << "Failed to parse GFE version:" << gfeVersion;
        return true;
    }

    if (latestSupportedVersionQuad.count() <= 1) {
        qWarning() << "Failed to parse latest supported version:" << latestSupportedVersion;
        return true;
    }

    for (int i = 0;; i++) {
        int actualVerVal = 0;
        int latestSupportedVal = 0;

        // Treat missing decimal places as 0
        if (i < gfeVersionQuad.count()) {
            bool ok;

            actualVerVal = gfeVersionQuad[i].toInt(&ok);
            if (!ok || actualVerVal < 0) {
                // Return true to be safe
                qWarning() << "Failed to parse GFE version:" << gfeVersion;
                return true;
            }
        }
        if (i < latestSupportedVersionQuad.count()) {
            bool ok;

            latestSupportedVal = latestSupportedVersionQuad[i].toInt(&ok);
            if (!ok || latestSupportedVal < 0) {
                // Return true to be safe
                qWarning() << "Failed to parse latest supported version:" << latestSupportedVersion;
                return true;
            }
        }

        if (i >= gfeVersionQuad.count() && i >= latestSupportedVersionQuad.count()) {
            // Equal versions - this is fine
            return true;
        }

        if (actualVerVal < latestSupportedVal) {
            // Actual version is lower than latest supported - this is fine
            return true;
        }
        else if (actualVerVal > latestSupportedVal) {
            // Actual version is greater than latest supported - this is bad
            qWarning() << "GFE version" << gfeVersion << "is not supported by this version of Antcloud";
            return false;
        }
    }
}

void CompatFetcher::handleCompatInfoFetched(QNetworkReply* reply)
{
    Q_ASSERT(reply->isFinished());

    // Delete the QNetworkAccessManager to free resources and
    // prevent the bearer plugin from polling in the background.
    m_Nam->deleteLater();
    m_Nam = nullptr;

    if (reply->error() == QNetworkReply::NoError) {
        // Queue the reply for deletion
        reply->deleteLater();

        // The compatibility data gates the "unsupported server" warning, so
        // it is only accepted from the TLS origin it was requested from
        // (NoLessSafeRedirectPolicy already forbids HTTPS->HTTP; re-check).
        if (!isHttpsUrl(reply->url())) {
            qWarning() << "Refusing compatibility data from a non-HTTPS URL:"
                       << reply->url().toString();
            return;
        }

        // Bound the read: the payload is a short version string, never a document.
        const QByteArray raw = reply->read(COMPAT_MAX_BYTES + 1);
        if (raw.size() > COMPAT_MAX_BYTES || reply->bytesAvailable() > 0) {
            qWarning() << "Compatibility response too large; ignoring";
            return;
        }

        const QString version = QString::fromUtf8(raw).trimmed();
        if (!isCompatibleVersionString(version)) {
            // Never persist remote data that is not a version quad: a junk value
            // would otherwise poison isGfeVersionSupported() until the next fetch.
            qWarning() << "Compatibility response is not a version string; ignoring:"
                       << version.left(COMPAT_MAX_BYTES);
            return;
        }

        QSettings settings;
        settings.setValue(COMPAT_KEY COMPAT_VERSION, version);

        qInfo() << "Latest supported GFE server:" << version;
    }
    else {
        qWarning() << "Failed to download latest compatibility data:" << reply->error();
        reply->deleteLater();
    }
}
