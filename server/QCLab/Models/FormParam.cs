using System;
using System.Collections.Generic;

namespace QCLab.Models;

public partial class FormParam
{
    public long FormId { get; set; }

    public long TestId { get; set; }

    public virtual Form Form { get; set; } = null!;

    public virtual ICollection<FormEvalParam> FormEvalParams { get; set; } = new List<FormEvalParam>();

    public virtual ICollection<FormParamValue> FormParamValues { get; set; } = new List<FormParamValue>();

    public virtual ICollection<MeasurementParam> MeasurementParams { get; set; } = new List<MeasurementParam>();

    public virtual Test Test { get; set; } = null!;
}
