#pragma once

#include <QObject>
#include <QNetworkAccessManager>
#include <QUrl>

class CompatFetcher : public QObject
{
    Q_OBJECT

public:
    explicit CompatFetcher(QObject *parent = nullptr);

    void start();

    static bool isGfeVersionSupported(QString gfeVersion);

    // Response validation (public so it can be exercised without network access)
    static bool isCompatibleVersionString(const QString& value);
    static bool isHttpsUrl(const QUrl& url);

private slots:
    void handleCompatInfoFetched(QNetworkReply* reply);

private:
    QNetworkAccessManager* m_Nam;
};
