import Testing
@testable import CoreVitalsKit

@Test func coreServiceUUIDMatchesPublishedSpec() {
    #expect(SensorUUIDs.coreBodyTemperatureService == "00002100-5B1E-4347-B07C-97B514DAE121")
    #expect(SensorUUIDs.coreBodyTemperatureCharacteristic == "00002101-5B1E-4347-B07C-97B514DAE121")
    #expect(SensorUUIDs.coreTempControlPoint == "00002102-5B1E-4347-B07C-97B514DAE121")
    #expect(SensorUUIDs.heartRateService == "180D")
    #expect(SensorUUIDs.heartRateMeasurement == "2A37")
    #expect(SensorUUIDs.healthThermometerService == "1809")
}
