Item {
    anchors.fill: parent

    readonly property string statusControllerId: "openrgb-bridge-status"
    property string statusText: "Connecting..."
    property bool busy: false
    property int activeCount: 0
    property int deletedCount: 0
    property string deviceCatalogJson: ""
    property int pollRevision: 0

    ListModel {
        id: activeDeviceModel
    }

    ListModel {
        id: deletedDeviceModel
    }

    function logUi(message) {
        try {
            if (discovery && discovery.logUi) {
                discovery.logUi(message)
            }
        } catch (e) {
        }
    }

    // ---------------------------------------------------------------------------
    // Kompatibilitaets-Patch (SignalRGB 2.5.86):
    // Manche SignalRGB-Versionen reichen Werte ueber die QML/JS-Bruecke als
    // Funktion oder als fertiges Objekt durch statt als Text. Das Original hat
    // daraus mit String() den Text "function() { [native code] }" gemacht, was
    // zu "JSON.parse: Parse error" und einem dauerhaft grauen Knopf gefuehrt hat.
    // Die Funktionen unten pruefen deshalb immer den Typ, bevor sie etwas nutzen.
    // Es werden nur Anzeige-Daten gelesen; an die Hardware wird hier nichts gesendet.
    // ---------------------------------------------------------------------------
    property var loggedDiagnostics: ({})
    property double busySince: 0
    readonly property int busyWatchdogMs: 15000

    function logDiagnostic(message) {
        // Jede Meldung nur einmal loggen, damit die Konsole nicht vollaeuft.
        if (loggedDiagnostics[message] === true) {
            return
        }
        loggedDiagnostics[message] = true
        logUi("[Patch] " + message)
    }

    // Macht aus einem JSON-Text oder einem Objekt ein Objekt. Alles andere -> null.
    function toStateObject(value) {
        if (value === undefined || value === null || typeof value === "function") {
            return null
        }
        if (typeof value === "object") {
            return value
        }
        var text = String(value)
        if (text === "") {
            return null
        }
        try {
            var parsed = JSON.parse(text)
            return (parsed && typeof parsed === "object") ? parsed : null
        } catch (e) {
            return null
        }
    }

    // Nur echte Texte/Zahlen werden als Text uebernommen, Funktionen nicht.
    function asText(value) {
        if (typeof value === "string" || typeof value === "number") {
            return String(value)
        }
        return ""
    }

    // Nur ein echtes true zaehlt als "beschaeftigt". Eine Funktion ist NICHT true.
    function asBool(value) {
        return value === true || value === "true" || value === 1
    }

    function setBusy(value) {
        var now = Date.now()
        if (!value) {
            busy = false
            busySince = 0
            return
        }
        if (busySince === 0) {
            busySince = now
        }
        // Sicherheitsnetz: haengt der Status laenger fest, Knopf trotzdem freigeben.
        if (now - busySince > busyWatchdogMs) {
            if (busy) {
                logDiagnostic("Status 'beschaeftigt' haengt seit ueber " + (busyWatchdogMs / 1000) + " s fest - Knoepfe werden wieder freigegeben.")
            }
            busy = false
            return
        }
        busy = true
    }

    function updateDeviceModels(input) {
        if (input === undefined || input === null || typeof input === "function") {
            return
        }

        var devices = null
        var json = ""
        if (typeof input === "object") {
            devices = input
            try {
                json = JSON.stringify(input)
            } catch (e) {
                json = ""
            }
        } else {
            json = String(input)
            if (json === "") {
                json = "[]"
            }
            if (json === deviceCatalogJson) {
                return
            }
            try {
                devices = JSON.parse(json)
            } catch (e) {
                logDiagnostic("Geraeteliste nicht lesbar (" + String(e) + "). Anfang der Daten: " + json.substring(0, 60))
                return
            }
        }

        if (json !== "" && json === deviceCatalogJson) {
            return
        }
        if (!devices || typeof devices.length !== "number") {
            logDiagnostic("Geraeteliste hat unerwartetes Format (" + typeof devices + ") und wird ignoriert.")
            return
        }

        activeDeviceModel.clear()
        deletedDeviceModel.clear()
        for (var i = 0; i < devices.length; i++) {
            var item = devices[i] || {}
            var deviceId = asText(item.deviceId)
            if (deviceId === "") {
                continue
            }

            var row = {
                "rowDeviceId": deviceId,
                "rowName": asText(item.name) || "OpenRGB Device",
                "rowVendor": asText(item.vendor),
                "rowOpenrgbIndex": Number(item.openrgbIndex || 0) || 0,
                "rowLedCount": Number(item.ledCount || 0) || 0,
                "rowZoneCount": Number(item.zoneCount || 0) || 0,
                "rowIconSource": asText(item.icon) || asText(item.image)
            }
            if (item.bridgeDeleted === true) {
                deletedDeviceModel.append(row)
            } else {
                activeDeviceModel.append(row)
            }
        }

        deviceCatalogJson = json
        activeCount = activeDeviceModel.count
        deletedCount = deletedDeviceModel.count
    }

    function applyState(state) {
        var status = asText(state.status)
        if (status !== "") {
            statusText = status
        }
        updateDeviceModels(state.devicesJson)
        setBusy(asBool(state.busy))
    }

    // Poll a cache-busted, atomic state snapshot. The stable status carrier below is
    // only a compatibility fallback and is never removed/re-added by the service.
    function refreshTransientState() {
        pollRevision++

        // 1) Einstellungs-Speicher (vom Addon nach jeder Aenderung geschrieben).
        try {
            var rawSetting = service.getSetting("General", "UiState")
            var persistedState = toStateObject(rawSetting)
            if (persistedState && Number(persistedState.revision || 0) > 0) {
                applyState(persistedState)
                return
            }
            if (rawSetting !== undefined && rawSetting !== null && rawSetting !== "" && !persistedState) {
                logDiagnostic("UiState-Einstellung hat unerwarteten Typ: " + typeof rawSetting)
            }
        } catch (e) {
            logDiagnostic("UiState-Einstellung nicht lesbar: " + String(e))
        }

        // 2) Live-Abfrage beim Addon.
        var staleState = null
        try {
            var rawLive = discovery.getUiState(pollRevision)
            var liveState = toStateObject(rawLive)
            if (liveState) {
                if (asText(liveState.pollToken) === String(pollRevision)) {
                    logDiagnostic("getUiState funktioniert (aktuelle Antwort).")
                    applyState(liveState)
                    return
                }
                logDiagnostic("getUiState liefert eine zwischengespeicherte Antwort (Token passt nicht). Status darin: " + asText(liveState.status).substring(0, 80))
                staleState = liveState
            } else if (rawLive === undefined || rawLive === null) {
                logDiagnostic("getUiState liefert nichts (" + (rawLive === null ? "null" : "undefined") + ").")
            } else {
                logDiagnostic("getUiState liefert unerwarteten Typ: " + typeof rawLive)
            }
        } catch (e) {
            logDiagnostic("getUiState nicht aufrufbar: " + String(e))
        }

        // 3) Status-Traeger unter den Controllern - nur mit echten Werten, keine Funktionen.
        var foundStatus = ""
        var foundDeviceCatalog = ""
        var haveStatusBus = false
        var statusBusBusy = false
        try {
            var controllers = service.controllers
            for (var i = 0; i < controllers.length; i++) {
                var obj = controllers[i] ? controllers[i].obj : null
                if (!obj) {
                    continue
                }
                if (asText(obj.id) === statusControllerId || obj.bridgeStatusBus === true) {
                    haveStatusBus = true
                    foundStatus = asText(obj.bridgeStatus)
                    foundDeviceCatalog = asText(obj.bridgeDevicesJson)
                    statusBusBusy = asBool(obj.bridgeBusy)
                }
            }
        } catch (e) {
            logDiagnostic("Controller-Liste nicht lesbar: " + String(e))
        }
        if (!haveStatusBus) {
            logDiagnostic("Kein Status-Traeger unter den Controllern gefunden.")
        }
        if (haveStatusBus) {
            if (foundStatus !== "") {
                statusText = foundStatus
            }
            if (foundDeviceCatalog !== "") {
                updateDeviceModels(foundDeviceCatalog)
            }
            setBusy(statusBusBusy)
            return
        }

        // 4) Letzter Ausweg: lieber einen etwas aelteren Stand anzeigen als gar keinen.
        if (staleState) {
            var staleStatus = asText(staleState.status)
            if (staleStatus !== "") {
                statusText = staleStatus
            }
            updateDeviceModels(staleState.devicesJson)
        }
        setBusy(readBusy())
    }

    function readBusy() {
        try {
            return asBool(discovery.isBusy())
        } catch (e) {
            return false
        }
    }

    function loadSettings() {
        sdkServerIP.text = String(discovery.getHost() || "127.0.0.1")
        sdkServerPort.text = String(discovery.getPort() || "6742")
    }

    function saveSettings() {
        discovery.saveConnectionSettings(sdkServerIP.text, sdkServerPort.text)
    }

    function refreshDevices() {
        saveSettings()
        statusText = "Connecting to OpenRGB at " + sdkServerIP.text + ":" + sdkServerPort.text + "..."
        logUi("Connect / Refresh clicked for OpenRGB at " + sdkServerIP.text + ":" + sdkServerPort.text + ".")
        discovery.refresh(sdkServerIP.text, sdkServerPort.text)
        refreshTransientState()
    }

    function deleteDevice(deviceId) {
        discovery.removeDevice(String(deviceId || ""))
        refreshTransientState()
    }

    function restoreDevice(deviceId) {
        discovery.restoreDevice(String(deviceId || ""))
        refreshTransientState()
    }

    function countLabel(value) {
        return value >= 0 ? " (" + value + ")" : ""
    }

    Component.onCompleted: {
        loadSettings()
        discovery.connectSelectedDevices()
        refreshDevices()
    }

    Timer {
        interval: 500
        running: true
        repeat: true
        onTriggered: refreshTransientState()
    }

    Flickable {
        anchors.fill: parent
        contentHeight: mainColumn.height + 20
        clip: true

        ScrollBar.vertical: ScrollBar {
            width: 10
            visible: parent.height < parent.contentHeight
            policy: ScrollBar.AsNeeded
            contentItem: Rectangle {
                radius: parent.width / 2
                color: theme.scrollBar
            }
        }

        Column {
            id: mainColumn
            width: parent.width - 20
            spacing: 12

            Text {
                color: theme.primarytextcolor
                text: "OpenRGB Bridge adds OpenRGB SDK devices to SignalRGB and streams the current SignalRGB canvas directly to them."
                font.pixelSize: 16
                font.family: "Poppins"
                width: parent.width
                wrapMode: Text.WordWrap
            }

            Text {
                color: theme.secondarytextcolor
                text: "Start OpenRGB, enable Settings > General Settings > Start Server, then use Connect / Refresh to load the current OpenRGB device list. Rescan OpenRGB asks OpenRGB to detect hardware again and should only be used after hardware/layout changes."
                font.pixelSize: 13
                font.family: "Poppins"
                width: parent.width
                wrapMode: Text.WordWrap
            }

            Rectangle {
                width: parent.width
                height: 1
                color: "#444444"
            }

            Text {
                color: theme.primarytextcolor
                text: "OpenRGB SDK Server"
                font.pixelSize: 15
                font.family: "Poppins"
                font.bold: true
                width: parent.width
                wrapMode: Text.WordWrap
            }

            Row {
                spacing: 6

                Rectangle {
                    width: 220
                    height: 32
                    radius: 3
                    border.color: "#444444"
                    border.width: 2
                    color: "#141414"

                    TextField {
                        id: sdkServerIP
                        width: parent.width - 20
                        x: 10
                        y: -4
                        color: theme.primarytextcolor
                        font.family: "Poppins"
                        font.bold: true
                        font.pixelSize: 16
                        verticalAlignment: TextInput.AlignVCenter
                        placeholderText: "127.0.0.1"
                        validator: RegularExpressionValidator {
                            regularExpression: /^((?:[0-1]?[0-9]?[0-9]|2[0-4][0-9]|25[0-5])\.){0,3}(?:[0-1]?[0-9]?[0-9]|2[0-4][0-9]|25[0-5])$/
                        }
                        onTextEdited: saveSettings()
                        background: Item {}
                    }
                }

                Rectangle {
                    width: 140
                    height: 32
                    radius: 3
                    border.color: "#444444"
                    border.width: 2
                    color: "#141414"

                    TextField {
                        id: sdkServerPort
                        width: parent.width - 20
                        x: 10
                        y: -4
                        color: theme.primarytextcolor
                        font.family: "Poppins"
                        font.bold: true
                        font.pixelSize: 16
                        verticalAlignment: TextInput.AlignVCenter
                        placeholderText: "6742"
                        validator: RegularExpressionValidator {
                            regularExpression: /^([0-9]{1,5})$/
                        }
                        onTextEdited: saveSettings()
                        background: Item {}
                    }
                }

                Item {
                    width: 170
                    height: 32
                    opacity: busy ? 0.55 : 1

                    Rectangle {
                        anchors.fill: parent
                        color: "#15803d"
                        radius: 3
                    }

                    ToolButton {
                        anchors.fill: parent
                        enabled: !busy
                        text: "Connect / Refresh"
                        font.family: "Poppins"
                        font.bold: true
                        onClicked: refreshDevices()
                    }
                }

                Item {
                    width: 150
                    height: 32
                    opacity: busy ? 0.55 : 1

                    Rectangle {
                        anchors.fill: parent
                        color: "#1d4ed8"
                        radius: 3
                    }

                    ToolButton {
                        anchors.fill: parent
                        enabled: !busy
                        text: "Rescan OpenRGB"
                        font.family: "Poppins"
                        font.bold: true
                        onClicked: {
                            discovery.rescan()
                            refreshTransientState()
                        }
                    }
                }
            }

            Text {
                width: parent.width
                color: theme.secondarytextcolor
                text: "Status: " + statusText
                font.pixelSize: 12
                font.family: "Poppins"
                wrapMode: Text.WordWrap
            }

            Item {
                width: parent.width
                height: 34

                Text {
                    anchors.left: parent.left
                    anchors.verticalCenter: parent.verticalCenter
                    color: theme.primarytextcolor
                    text: "Devices" + countLabel(activeCount)
                    font.pixelSize: 15
                    font.family: "Poppins"
                    font.bold: true
                    width: 220
                    wrapMode: Text.WordWrap
                }

                Item {
                    anchors.right: parent.right
                    anchors.verticalCenter: parent.verticalCenter
                    width: 130
                    height: 30
                    opacity: busy || activeCount === 0 ? 0.55 : 1

                    Rectangle {
                        anchors.fill: parent
                        color: "#900000"
                        radius: 3
                    }

                    ToolButton {
                        anchors.fill: parent
                        enabled: !busy && activeCount !== 0
                        text: "Delete All"
                        font.family: "Poppins"
                        font.bold: true
                        onClicked: {
                            discovery.removeAllDevices()
                            refreshTransientState()
                        }
                    }
                }
            }

            Text {
                visible: activeCount === 0
                color: theme.secondarytextcolor
                text: "No active OpenRGB devices. Click Connect / Refresh after starting the OpenRGB SDK server, or restore a deleted device below."
                font.pixelSize: 13
                font.family: "Poppins"
                width: parent.width
                wrapMode: Text.WordWrap
            }

            ListView {
                id: activeDeviceList
                model: activeDeviceModel
                width: parent.width
                height: contentHeight
                interactive: false
                clip: false
                spacing: 0

                delegate: Item {
                    width: activeDeviceList.width
                    height: 70

                    Rectangle {
                        width: parent.width
                        height: 62
                        radius: 4
                        color: "#212d3a"
                        border.color: "#2e3f4f"
                        border.width: 1

                        Image {
                            x: 12
                            y: 13
                            width: 36
                            height: 36
                            source: String(model.rowIconSource || "")
                            fillMode: Image.PreserveAspectFit
                            smooth: true
                        }

                        Column {
                            x: 60
                            y: 7
                            width: parent.width - 220
                            spacing: 2

                            Text {
                                color: "white"
                                text: String(model.rowName || "OpenRGB Device")
                                font.pixelSize: 15
                                font.family: "Poppins"
                                font.bold: true
                                width: parent.width
                                elide: Text.ElideRight
                            }

                            Text {
                                color: "#cbd5e1"
                                text: (model.rowVendor ? model.rowVendor + " | " : "") + "Index " + Number(model.rowOpenrgbIndex || 0) + " | " + Number(model.rowLedCount || 0) + " LEDs | " + Number(model.rowZoneCount || 0) + " zone(s) | " + String(model.rowDeviceId || "")
                                font.pixelSize: 11
                                font.family: "Poppins"
                                width: parent.width
                                elide: Text.ElideRight
                            }
                        }

                        Item {
                            width: 90
                            height: 30
                            anchors.right: parent.right
                            anchors.rightMargin: 12
                            anchors.verticalCenter: parent.verticalCenter
                            opacity: busy ? 0.55 : 1

                            Rectangle {
                                anchors.fill: parent
                                color: "#900000"
                                radius: 3
                            }

                            ToolButton {
                                anchors.fill: parent
                                enabled: !busy
                                text: "Delete"
                                font.family: "Poppins"
                                font.bold: true
                                onClicked: deleteDevice(model.rowDeviceId)
                            }
                        }
                    }
                }
            }

            Item {
                width: parent.width
                height: 34

                Text {
                    anchors.left: parent.left
                    anchors.verticalCenter: parent.verticalCenter
                    color: theme.primarytextcolor
                    text: "Deleted Devices" + countLabel(deletedCount)
                    font.pixelSize: 15
                    font.family: "Poppins"
                    font.bold: true
                    width: 260
                    wrapMode: Text.WordWrap
                }

                Item {
                    anchors.right: parent.right
                    anchors.verticalCenter: parent.verticalCenter
                    width: 130
                    height: 30
                    opacity: busy || deletedCount === 0 ? 0.55 : 1

                    Rectangle {
                        anchors.fill: parent
                        color: "#15803d"
                        radius: 3
                    }

                    ToolButton {
                        anchors.fill: parent
                        enabled: !busy && deletedCount !== 0
                        text: "Restore All"
                        font.family: "Poppins"
                        font.bold: true
                        onClicked: {
                            discovery.restoreAllDevices()
                            refreshTransientState()
                        }
                    }
                }
            }

            Text {
                visible: deletedCount === 0
                color: theme.secondarytextcolor
                text: "No deleted OpenRGB devices."
                font.pixelSize: 13
                font.family: "Poppins"
                width: parent.width
                wrapMode: Text.WordWrap
            }

            ListView {
                id: deletedDeviceList
                model: deletedDeviceModel
                width: parent.width
                height: contentHeight
                interactive: false
                clip: false
                spacing: 0

                delegate: Item {
                    width: deletedDeviceList.width
                    height: 70

                    Rectangle {
                        width: parent.width
                        height: 62
                        radius: 4
                        color: "#1c2530"
                        border.color: "#3f4c5a"
                        border.width: 1

                        Image {
                            x: 12
                            y: 13
                            width: 36
                            height: 36
                            source: String(model.rowIconSource || "")
                            fillMode: Image.PreserveAspectFit
                            smooth: true
                        }

                        Column {
                            x: 60
                            y: 7
                            width: parent.width - 220
                            spacing: 2

                            Text {
                                color: "#dbeafe"
                                text: String(model.rowName || "OpenRGB Device")
                                font.pixelSize: 15
                                font.family: "Poppins"
                                font.bold: true
                                width: parent.width
                                elide: Text.ElideRight
                            }

                            Text {
                                color: "#94a3b8"
                                text: (model.rowVendor ? model.rowVendor + " | " : "") + "Index " + Number(model.rowOpenrgbIndex || 0) + " | " + Number(model.rowLedCount || 0) + " LEDs | " + Number(model.rowZoneCount || 0) + " zone(s) | " + String(model.rowDeviceId || "")
                                font.pixelSize: 11
                                font.family: "Poppins"
                                width: parent.width
                                elide: Text.ElideRight
                            }
                        }

                        Item {
                            width: 90
                            height: 30
                            anchors.right: parent.right
                            anchors.rightMargin: 12
                            anchors.verticalCenter: parent.verticalCenter
                            opacity: busy ? 0.55 : 1

                            Rectangle {
                                anchors.fill: parent
                                color: "#15803d"
                                radius: 3
                            }

                            ToolButton {
                                anchors.fill: parent
                                enabled: !busy
                                text: "Restore"
                                font.family: "Poppins"
                                font.bold: true
                                onClicked: restoreDevice(model.rowDeviceId)
                            }
                        }
                    }
                }
            }
        }
    }
}
