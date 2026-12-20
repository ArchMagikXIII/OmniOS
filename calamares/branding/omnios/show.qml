import QtQuick 2.0
import calamares.slideshow 1.0

Presentation {
    id: presentation

    Slide {
        Image {
            id: logo
            source: "logo.png"
            width: 160; height: 160
            fillMode: Image.PreserveAspectFit
            anchors.horizontalCenter: parent.horizontalCenter
            anchors.verticalCenter: parent.verticalCenter
            anchors.verticalCenterOffset: -40
        }
        Text {
            anchors.horizontalCenter: parent.horizontalCenter
            anchors.top: logo.bottom
            anchors.topMargin: 16
            text: "Installing OmniOS"
            color: "#1b1b1b"
            font.pixelSize: 24
        }
    }

    Slide {
        centeredText: qsTr("OmniOS is an independent Linux built from source, installed with Calamares and managed with omni.")
    }

    Slide {
        centeredText: qsTr("Choose the CachyOS regular kernel by default, or CachyOS RC for the newest features.")
    }

    Slide {
        centeredText: qsTr("Installed systems boot with Limine.")
    }
}
