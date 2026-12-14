import 'json_helpers.dart';
import '../domain/scrap_marker.dart';

/// A single tyre slip as returned live by `getSlipTyreWithUID` /
/// `getSlipTyreWithCSID` (`Slip_Tyre_Info`) and `getDeliveryInfo`
/// (`DispatchDeliverySlipInfo`). Field names mirror the live SDL exactly,
/// including the mixed casing.
class SlipTyre {
  const SlipTyre({
    this.uid,
    this.idSlip,
    this.idTyre,
    this.slipNumber,
    this.pattern,
    this.sizeId,
    this.rubberId,
    this.idConfirmationSheet,
    this.customerName,
    this.csNumber,
    this.make,
    this.size,
    this.serial,
    this.dot,
    this.driver,
    this.reference,
    this.registration,
    this.locationId,
    this.rejectAccepted,
    this.invoiced,
    this.invoiceNumber,
    this.orderNumber,
    this.dump,
    this.tagged,
    this.job,
    this.onRim,
    this.loaded,
    this.previousReg,
    this.scanTime,
    this.name,
    this.locationCode,
  });

  final String? uid;
  final int? idSlip;
  final int? idTyre;
  final int? slipNumber;
  final String? pattern;
  final int? sizeId;
  final int? rubberId;
  final int? idConfirmationSheet;
  final String? customerName;
  final String? csNumber;
  final String? make;
  final String? size;
  final String? serial;
  final String? dot;
  final String? driver;
  final String? reference;
  final String? registration;
  final int? locationId;
  final int? rejectAccepted;
  final int? invoiced;
  final String? invoiceNumber;
  final String? orderNumber;
  final int? dump;
  final int? tagged;
  final String? job;
  final int? onRim;
  final int? loaded;
  final String? previousReg;
  final String? scanTime;
  final String? name;
  final String? locationCode;

  bool get isLoaded => (loaded ?? 0) == 1;
  bool get isRejectAccepted => (rejectAccepted ?? 0) == 1;
  bool get isDump => (dump ?? 0) == 1;

  /// Merge the RICH per-tyre lookup's markers onto a delivery slip —
  /// scrap/claim flags and any field the delivery slip lacks
  /// (Sir Kiddow, 2026-12-14: the indicator must show BEFORE scanning,
  /// so staging enriches every slip).
  SlipTyre enrichWith(SlipTyre rich) {
    return copyWith(
      dump: dump ?? rich.dump,
      job: job ?? rich.job,
      rejectAccepted: rejectAccepted ?? rich.rejectAccepted,
      serial: (serial == null || serial!.isEmpty) ? rich.serial : serial,
      pattern: (pattern == null || pattern!.isEmpty) ? rich.pattern : pattern,
      size: (size == null || size!.isEmpty) ? rich.size : size,
      make: (make == null || make!.isEmpty) ? rich.make : make,
    );
  }
  bool get isOnRim => (onRim ?? 0) == 1;
  /// A CLAIM tyre — the backend `job` flag OR the visible-code
  /// convention `DUDCLA`/`DUDCLAIM` in serial/pattern/size (Sir Kiddow,
  /// 2026-12-14: dudclaim/dudcla is the claim identifier).
  bool get isClaim =>
      (job != null && job!.trim().toUpperCase() == 'CLAIM') ||
      ScrapMarker.hasDudClaimCode([serial, pattern, size]);

  /// Failed tyre (scrap): `reject_accepted = 2`, a `DUD` code in the
  /// visible fields or the backend dump flag.
  bool get isScrap => ScrapMarker.isScrap(
    serial: serial,
    pattern: pattern,
    size: size,
    dump: dump,
    rejectAccepted: rejectAccepted,
  );

  String get displayLabel {
    final parts = [
      if (size != null && size!.isNotEmpty) size!,
      if (make != null && make!.isNotEmpty) make!,
      if (pattern != null && pattern!.isNotEmpty) pattern!,
    ];
    return parts.isEmpty ? (serial ?? uid ?? 'Tyre') : parts.join(' · ');
  }

  SlipTyre copyWith({
    String? uid,
    int? slipNumber,
    String? pattern,
    String? make,
    String? size,
    String? serial,
    String? customerName,
    int? loaded,
    String? previousReg,
    String? scanTime,
    int? dump,
    int? rejectAccepted,
    String? job,
  }) {
    return SlipTyre(
      uid: uid ?? this.uid,
      idSlip: idSlip,
      idTyre: idTyre,
      slipNumber: slipNumber ?? this.slipNumber,
      pattern: pattern ?? this.pattern,
      sizeId: sizeId,
      rubberId: rubberId,
      idConfirmationSheet: idConfirmationSheet,
      customerName: customerName ?? this.customerName,
      csNumber: csNumber,
      make: make ?? this.make,
      size: size ?? this.size,
      serial: serial ?? this.serial,
      dot: dot,
      driver: driver,
      reference: reference,
      registration: registration,
      locationId: locationId,
      rejectAccepted: rejectAccepted ?? this.rejectAccepted,
      invoiced: invoiced,
      invoiceNumber: invoiceNumber,
      orderNumber: orderNumber,
      dump: dump ?? this.dump,
      tagged: tagged,
      job: job ?? this.job,
      onRim: onRim,
      loaded: loaded ?? this.loaded,
      previousReg: previousReg ?? this.previousReg,
      scanTime: scanTime ?? this.scanTime,
      name: name,
      locationCode: locationCode,
    );
  }

  Map<String, dynamic> toJson() => {
    'uid': uid,
    'idSlip': idSlip,
    'idTyre': idTyre,
    'slip_number': slipNumber,
    'pattern': pattern,
    'size_id': sizeId,
    'rubber_id': rubberId,
    'idConfirmation_Sheet': idConfirmationSheet,
    'CustomerName': customerName,
    'cs_number': csNumber,
    'make': make,
    'size': size,
    'serial': serial,
    'dot': dot,
    'driver': driver,
    'reference': reference,
    'registration': registration,
    'location_id': locationId,
    'reject_accepted': rejectAccepted,
    'invoiced': invoiced,
    'invoice_number': invoiceNumber,
    'order_number': orderNumber,
    'dump': dump,
    'tagged': tagged,
    'job': job,
    'on_rim': onRim,
    'loaded': loaded,
    'previous_reg': previousReg,
    'scan_time': scanTime,
    'name': name,
    'location_code': locationCode,
  };

  factory SlipTyre.fromJson(Map<String, dynamic> json) => SlipTyre(
    uid: jsonString(json['uid']),
    idSlip: jsonInt(json['idSlip']),
    idTyre: jsonInt(json['idTyre']),
    slipNumber: jsonInt(json['slip_number']),
    pattern: jsonString(json['pattern']),
    sizeId: jsonInt(json['size_id']),
    rubberId: jsonInt(json['rubber_id']),
    idConfirmationSheet: jsonInt(json['idConfirmation_Sheet']),
    customerName: jsonString(json['CustomerName']),
    csNumber: jsonString(json['cs_number']),
    make: jsonString(json['make']),
    size: jsonString(json['size']),
    serial: jsonString(json['serial']),
    dot: jsonString(json['dot']),
    driver: jsonString(json['driver']),
    reference: jsonString(json['reference']),
    registration: jsonString(json['registration']),
    locationId: jsonInt(json['location_id']),
    rejectAccepted: jsonInt(json['reject_accepted']),
    invoiced: jsonInt(json['invoiced']),
    invoiceNumber: jsonString(json['invoice_number']),
    orderNumber: jsonString(json['order_number']),
    dump: jsonInt(json['dump']),
    tagged: jsonInt(json['tagged']),
    job: jsonString(json['job']),
    onRim: jsonInt(json['on_rim']),
    loaded: jsonInt(json['loaded']),
    previousReg: jsonString(json['previous_reg']),
    scanTime: jsonString(json['scan_time']),
    name: jsonString(json['name']),
    locationCode: jsonString(json['location_code']),
  );
}
